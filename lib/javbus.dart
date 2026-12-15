import 'models.dart';
import 'zh_script.dart';

/// 日本AV（JavDB 主路）純邏輯：番號配對、詳情 refs 解析、
/// 可見門檻、底部欄收納、女優追蹤記錄與新作 diff、演員名變體。
/// 唔依賴 Flutter，方便單元測試；UI 在 lib/ui/javbus/。

const javbusSourceId = 'javbus';

/// 番號列表分類。實測 2026-12-14：有碼 JavDB 公開，無碼 JavDB
/// 要登入行 JavBus 後備；FC2 JavDB 要登入、JavBus 無 FC2 目錄。
/// fix14 加 JavDB 登入（跟模組同一套瀏覽器登入保存）：FC2
/// 分類登入後先出 chip，未登入唔出死 chip。
enum JavbusListKind { censored, uncensored, fc2 }

/// 排行榜公開項（實測）：有碼日／週／月榜、FANZA 成人獎。
const javbusRankOptions = <(String, String)>[
  ('rank:daily', '有码日榜'),
  ('rank:weekly', '有码周榜'),
  ('rank:monthly', '有码月榜'),
  ('rank:fanza', 'FANZA成人奖'),
];

/// 排行榜登入後先有嘅項（fix14）：熱播、TOP250、無碼榜、
/// FC2 榜。未登入唔出 chip，唔好俾用戶撳入登入牆死路。
const javbusLoginRankOptions = <(String, String)>[
  ('rank:playback', '热播'),
  ('rank:top', 'TOP250'),
  ('rank:uncensored-daily', '无码日榜'),
  ('rank:uncensored-weekly', '无码周榜'),
  ('rank:uncensored-monthly', '无码月榜'),
  ('rank:fc2-daily', 'FC2日榜'),
  ('rank:fc2-weekly', 'FC2周榜'),
  ('rank:fc2-monthly', 'FC2月榜'),
];

/// 排行榜 chip 清單：登入後公開＋登入項齊出，未登入只有公開。
List<(String, String)> javbusRankOptionsFor({required bool loggedIn}) =>
    loggedIn
    ? [...javbusRankOptions, ...javbusLoginRankOptions]
    : javbusRankOptions;

/// 女優分類 category：有碼 JavDB /actors/censored 公開；無碼
/// JavDB 演員詳情要登入，行 JavBus /uncensored/actresses。
String javbusActressesCategory(JavbusListKind kind) =>
    kind == JavbusListKind.censored ? 'actresses' : 'actresses-uncensored';

/// 篩選組（跟模組 FilterBar 同款）：只留 JavBus 公開類別頁分組
/// （主題／角色／服裝／體型／行為／玩法／類別／其他，有碼無碼
/// 各自一套，2026-12-14 實測抽取）。「基本」已按用戶要求
/// 刪走；「排序」2026-12-15 加返發布日期排序（實測 JavDB
/// /censored?vst=1 係發布日期降序，同預設排序結果明顯唔同；
/// 無碼行 JavBus 本來已按日期排，再加本地日期排序保證）。
/// 年份／時長實測（2026-12-14）：JavDB 類別篩選
/// /tags（含年份／時長組）要登入，/censored 無年份／時長公開
/// 參數（year= 參數被忽略），日期排序列表封頂約 100 頁、
/// JavBus 列表封頂不足 200 頁，深年份篩選公開路徑做唔到，
/// 所以年份／時長唔出死 chip。類別列表行 JavBus genre 頁，
/// 一次只揀一個類別（見 javbusApplyPick）。
const _javbusSortGroup = CatalogFilterGroup('sort', '排序', [
  CatalogFilterOption('', '默认'),
  CatalogFilterOption('date', '发布日期'),
]);

/// 年份／時長篩選組（fix14，登入後先出）：JavDB /tags 篩選，
/// 核心登入後按站方連結文字解析參數（唔估參數名）。年份
/// 由今年起倒數；時長 code 同核心 dbDurationNumbers 對應。
List<CatalogFilterGroup> _javbusLoginFilterGroups() {
  final year = DateTime.now().year;
  return [
    CatalogFilterGroup('year', '年份', [
      const CatalogFilterOption('', '全部'),
      for (var y = year; y >= year - 19; y--) CatalogFilterOption('$y', '$y'),
    ]),
    const CatalogFilterGroup('duration', '時長', [
      CatalogFilterOption('', '全部'),
      CatalogFilterOption('lt60', '60分鐘以下'),
      CatalogFilterOption('60-90', '60-90分鐘'),
      CatalogFilterOption('90-120', '90-120分鐘'),
      CatalogFilterOption('120-180', '120-180分鐘'),
      CatalogFilterOption('gt180', '180分鐘以上'),
    ]),
  ];
}

List<CatalogFilterGroup> javbusFilterGroups(
  JavbusListKind kind, {
  bool loggedIn = false,
}) {
  final loginGroups = loggedIn
      ? _javbusLoginFilterGroups()
      : const <CatalogFilterGroup>[];
  if (kind == JavbusListKind.fc2) {
    // FC2 冇 JavBus 類別組可用：排序＋（登入後）年份／時長。
    return [_javbusSortGroup, ...loginGroups];
  }
  final groups = kind == JavbusListKind.censored
      ? const [
          _javbusSortGroup,
          CatalogFilterGroup('genre-主題', '主題', [
            CatalogFilterOption('', '全部'),
            CatalogFilterOption('62', '折磨'),
            CatalogFilterOption('5g', '嘔吐'),
            CatalogFilterOption('59', '觸手'),
            CatalogFilterOption('57', '蠻橫嬌羞'),
            CatalogFilterOption('52', '處男'),
            CatalogFilterOption('4y', '正太控'),
            CatalogFilterOption('4r', '出軌'),
            CatalogFilterOption('4e', '瘙癢'),
            CatalogFilterOption('4d', '運動'),
            CatalogFilterOption('4a', '女同接吻'),
            CatalogFilterOption('49', '性感的'),
            CatalogFilterOption('44', '美容院'),
            CatalogFilterOption('41', '處女'),
            CatalogFilterOption('40', '爛醉如泥的'),
            CatalogFilterOption('3x', '殘忍畫面'),
            CatalogFilterOption('3w', '妄想'),
            CatalogFilterOption('3v', '惡作劇'),
            CatalogFilterOption('3t', '學校作品'),
            CatalogFilterOption('3r', '粗暴'),
            CatalogFilterOption('3g', '通姦'),
            CatalogFilterOption('3e', '姐妹'),
            CatalogFilterOption('3d', '雙性人'),
            CatalogFilterOption('3c', '跳舞'),
            CatalogFilterOption('3b', '性奴'),
            CatalogFilterOption('37', '倒追'),
            CatalogFilterOption('35', '性騷擾'),
            CatalogFilterOption('2y', '其他'),
            CatalogFilterOption('2x', '戀腿癖'),
            CatalogFilterOption('2v', '偷窥'),
            CatalogFilterOption('2t', '花癡'),
            CatalogFilterOption('2r', '男同性恋'),
            CatalogFilterOption('2e', '情侶'),
            CatalogFilterOption('2d', '戀乳癖'),
            CatalogFilterOption('20', '亂倫'),
            CatalogFilterOption('1y', '其他戀物癖'),
            CatalogFilterOption('1u', '偶像藝人'),
            CatalogFilterOption('1i', '野外・露出'),
            CatalogFilterOption('1e', '獵豔'),
            CatalogFilterOption('1d', '女同性戀'),
            CatalogFilterOption('11', '企畫'),
            CatalogFilterOption('6h', '10枚組'),
            CatalogFilterOption('61', '科幻'),
            CatalogFilterOption('6i', '女優ベスト・総集編'),
            CatalogFilterOption('6j', '温泉'),
            CatalogFilterOption('6k', 'M男'),
            CatalogFilterOption('6l', '原作コラボ'),
            CatalogFilterOption('6n', '16時間以上作品'),
            CatalogFilterOption('6o', 'デカチン・巨根'),
            CatalogFilterOption('6p', 'ファン感謝・訪問'),
            CatalogFilterOption('6q', '動画'),
            CatalogFilterOption('6r', '巨尻'),
            CatalogFilterOption('6s', 'ハーレム'),
            CatalogFilterOption('6t', '日焼け'),
            CatalogFilterOption('6u', '早漏'),
            CatalogFilterOption('6v', 'キス・接吻'),
            CatalogFilterOption('6w', '汗だく'),
            CatalogFilterOption('77', 'スマホ専用縦動画'),
            CatalogFilterOption('7d', 'Vシネマ'),
            CatalogFilterOption('7c', 'Don Cipote\'s choice'),
            CatalogFilterOption('7f', 'アニメ'),
            CatalogFilterOption('7g', 'アクション'),
            CatalogFilterOption('7h', 'イメージビデオ（男性）'),
            CatalogFilterOption('7i', '孕ませ'),
            CatalogFilterOption('7j', 'ボーイズラブ'),
            CatalogFilterOption('7t', 'ビッチ'),
            CatalogFilterOption('7u', '特典あり（AVベースボール）'),
            CatalogFilterOption('7v', 'コミック雑誌'),
            CatalogFilterOption('7w', '時間停止'),
          ]),
          CatalogFilterGroup('genre-角色', '角色', [
            CatalogFilterOption('', '全部'),
            CatalogFilterOption('5w', '黑幫成員'),
            CatalogFilterOption('5k', '童年朋友'),
            CatalogFilterOption('5i', '公主'),
            CatalogFilterOption('5f', '亞洲女演員'),
            CatalogFilterOption('58', '伴侶'),
            CatalogFilterOption('4s', '講師'),
            CatalogFilterOption('4l', '婆婆'),
            CatalogFilterOption('4h', '格鬥家'),
            CatalogFilterOption('3o', '女檢察官'),
            CatalogFilterOption('39', '明星臉'),
            CatalogFilterOption('38', '女主人、女老板'),
            CatalogFilterOption('34', '模特兒'),
            CatalogFilterOption('32', '秘書'),
            CatalogFilterOption('30', '美少女'),
            CatalogFilterOption('2z', '新娘、年輕妻子'),
            CatalogFilterOption('2w', '姐姐'),
            CatalogFilterOption('2q', '格鬥家'),
            CatalogFilterOption('2o', '車掌小姐'),
            CatalogFilterOption('2f', '寡婦'),
            CatalogFilterOption('2b', '千金小姐'),
            CatalogFilterOption('2a', '白人'),
            CatalogFilterOption('29', '已婚婦女'),
            CatalogFilterOption('27', '女醫生'),
            CatalogFilterOption('26', '各種職業'),
            CatalogFilterOption('23', '妓女'),
            CatalogFilterOption('21', '賽車女郎'),
            CatalogFilterOption('1x', '女大學生'),
            CatalogFilterOption('1v', '展場女孩'),
            CatalogFilterOption('1n', '女教師'),
            CatalogFilterOption('1k', '母親'),
            CatalogFilterOption('1c', '家教'),
            CatalogFilterOption('17', '护士'),
            CatalogFilterOption('10', '蕩婦'),
            CatalogFilterOption('z', '黑人演員'),
            CatalogFilterOption('p', '女生'),
            CatalogFilterOption('c', '女主播'),
            CatalogFilterOption('b', '高中女生'),
            CatalogFilterOption('7', '服務生'),
            CatalogFilterOption('5r', '魔法少女'),
            CatalogFilterOption('65', '學生（其他）'),
            CatalogFilterOption('64', '動畫人物'),
            CatalogFilterOption('6c', '遊戲的真人版'),
            CatalogFilterOption('6f', '超級女英雄'),
          ]),
          CatalogFilterGroup('genre-服裝', '服裝', [
            CatalogFilterOption('', '全部'),
            CatalogFilterOption('5h', '女戰士'),
            CatalogFilterOption('5c', '及膝襪'),
            CatalogFilterOption('5b', '娃娃'),
            CatalogFilterOption('56', '女忍者'),
            CatalogFilterOption('55', '女裝人妖'),
            CatalogFilterOption('50', '內衣'),
            CatalogFilterOption('4z', '猥褻穿著'),
            CatalogFilterOption('4p', '兔女郎'),
            CatalogFilterOption('4n', '貓耳女'),
            CatalogFilterOption('4k', '��祭司'),
            CatalogFilterOption('4i', '泡泡襪'),
            CatalogFilterOption('3i', '制服'),
            CatalogFilterOption('3a', '緊身衣'),
            CatalogFilterOption('2s', '裸體圍裙'),
            CatalogFilterOption('2m', '迷你裙警察'),
            CatalogFilterOption('2l', '空中小姐'),
            CatalogFilterOption('28', '連褲襪'),
            CatalogFilterOption('1w', '身體意識'),
            CatalogFilterOption('18', 'OL'),
            CatalogFilterOption('12', '和服・喪服'),
            CatalogFilterOption('y', '體育服'),
            CatalogFilterOption('v', '內衣'),
            CatalogFilterOption('m', '水手服'),
            CatalogFilterOption('l', '學校泳裝'),
            CatalogFilterOption('k', '旗袍'),
            CatalogFilterOption('j', '女傭'),
            CatalogFilterOption('i', '迷你裙'),
            CatalogFilterOption('a', '校服'),
            CatalogFilterOption('9', '泳裝'),
            CatalogFilterOption('8', '眼鏡'),
            CatalogFilterOption('1', '角色扮演'),
            CatalogFilterOption('6b', '哥德蘿莉'),
          ]),
          CatalogFilterGroup('genre-體型', '體型', [
            CatalogFilterOption('', '全部'),
            CatalogFilterOption('5d', '超乳'),
            CatalogFilterOption('4x', '肌肉'),
            CatalogFilterOption('3n', '乳房'),
            CatalogFilterOption('3k', '嬌小的'),
            CatalogFilterOption('2k', '屁股'),
            CatalogFilterOption('2i', '高'),
            CatalogFilterOption('2g', '變性者'),
            CatalogFilterOption('22', '無毛'),
            CatalogFilterOption('1t', '胖女人'),
            CatalogFilterOption('1f', '苗條'),
            CatalogFilterOption('15', '孕婦'),
            CatalogFilterOption('13', '成熟的女人'),
            CatalogFilterOption('w', '蘿莉塔'),
            CatalogFilterOption('t', '貧乳・微乳'),
            CatalogFilterOption('e', '巨乳'),
          ]),
          CatalogFilterGroup('genre-行為', '行為', [
            CatalogFilterOption('', '全部'),
            CatalogFilterOption('4w', '顏面騎乘'),
            CatalogFilterOption('4t', '食糞'),
            CatalogFilterOption('4j', '足交'),
            CatalogFilterOption('47', '母乳'),
            CatalogFilterOption('46', '手指插入'),
            CatalogFilterOption('45', '按摩'),
            CatalogFilterOption('42', '女上位'),
            CatalogFilterOption('3q', '舔陰'),
            CatalogFilterOption('3l', '拳交'),
            CatalogFilterOption('3f', '深喉'),
            CatalogFilterOption('2h', '69'),
            CatalogFilterOption('24', '淫語'),
            CatalogFilterOption('1z', '潮吹'),
            CatalogFilterOption('1s', '乳交'),
            CatalogFilterOption('1r', '排便'),
            CatalogFilterOption('1p', '飲尿'),
            CatalogFilterOption('1o', '口交'),
            CatalogFilterOption('1j', '濫交'),
            CatalogFilterOption('19', '放尿'),
            CatalogFilterOption('x', '打手槍'),
            CatalogFilterOption('u', '吞精'),
            CatalogFilterOption('r', '肛交'),
            CatalogFilterOption('n', '顏射'),
            CatalogFilterOption('h', '自慰'),
            CatalogFilterOption('5', '顏射'),
            CatalogFilterOption('4', '中出'),
            CatalogFilterOption('6m', '肛内中出'),
          ]),
          CatalogFilterGroup('genre-玩法', '玩法', [
            CatalogFilterOption('', '全部'),
            CatalogFilterOption('51', '立即口交'),
            CatalogFilterOption('4f', '女優按摩棒'),
            CatalogFilterOption('4c', '子宮頸'),
            CatalogFilterOption('4b', '催眠'),
            CatalogFilterOption('3z', '乳液'),
            CatalogFilterOption('3y', '羞恥'),
            CatalogFilterOption('3s', '凌辱'),
            CatalogFilterOption('3p', '拘束'),
            CatalogFilterOption('3m', '輪姦'),
            CatalogFilterOption('3h', '插入異物'),
            CatalogFilterOption('36', '鴨嘴'),
            CatalogFilterOption('2u', '灌腸'),
            CatalogFilterOption('25', '監禁'),
            CatalogFilterOption('1q', '紧缚'),
            CatalogFilterOption('1m', '強姦'),
            CatalogFilterOption('1l', '藥物'),
            CatalogFilterOption('1h', '汽車性愛'),
            CatalogFilterOption('1b', 'SM'),
            CatalogFilterOption('1a', '糞便'),
            CatalogFilterOption('14', '玩具'),
            CatalogFilterOption('q', '跳蛋'),
            CatalogFilterOption('d', '緊縛'),
            CatalogFilterOption('6', '按摩棒'),
            CatalogFilterOption('3', '多P'),
            CatalogFilterOption('5m', '性愛'),
            CatalogFilterOption('5y', '假陽具'),
            CatalogFilterOption('63', '逆強姦'),
          ]),
          CatalogFilterGroup('genre-類別', '類別', [
            CatalogFilterOption('', '全部'),
            CatalogFilterOption('60', '合作作品'),
            CatalogFilterOption('5z', '恐怖'),
            CatalogFilterOption('5t', '給女性觀眾'),
            CatalogFilterOption('5s', '教學'),
            CatalogFilterOption('5q', 'DMM專屬'),
            CatalogFilterOption('5o', 'R-15'),
            CatalogFilterOption('5n', 'R-18'),
            CatalogFilterOption('5e', '3D'),
            CatalogFilterOption('5a', '特效'),
            CatalogFilterOption('54', '故事集'),
            CatalogFilterOption('53', '限時降價'),
            CatalogFilterOption('4v', '複刻版'),
            CatalogFilterOption('4u', '戲劇'),
            CatalogFilterOption('4q', '戀愛'),
            CatalogFilterOption('4o', '高畫質'),
            CatalogFilterOption('4m', '主觀視角'),
            CatalogFilterOption('48', '介紹影片'),
            CatalogFilterOption('43', '4小時以上作品'),
            CatalogFilterOption('3u', '薄馬賽克'),
            CatalogFilterOption('3j', '經典'),
            CatalogFilterOption('33', '首次亮相'),
            CatalogFilterOption('31', '數位馬賽克'),
            CatalogFilterOption('2p', '投稿'),
            CatalogFilterOption('2n', '纪录片'),
            CatalogFilterOption('2c', '國外進口'),
            CatalogFilterOption('1g', '第一人稱攝影'),
            CatalogFilterOption('16', '業餘'),
            CatalogFilterOption('s', '局部特寫'),
            CatalogFilterOption('o', '獨立製作'),
            CatalogFilterOption('g', 'DMM獨家'),
            CatalogFilterOption('f', '單體作品'),
            CatalogFilterOption('2', '合集'),
            CatalogFilterOption('hd', '高清'),
            CatalogFilterOption('sub', '字幕'),
            CatalogFilterOption('2j', '天堂TV'),
            CatalogFilterOption('4g', 'DVD多士爐'),
            CatalogFilterOption('66', 'AV OPEN 2014 スーパーヘビー'),
            CatalogFilterOption('69', 'AV OPEN 2014 ヘビー級'),
            CatalogFilterOption('6a', 'AV OPEN 2014 ミドル級'),
            CatalogFilterOption('70', 'AV OPEN 2015 マニア/フェチ部門'),
            CatalogFilterOption('71', 'AV OPEN 2015 熟女部門'),
            CatalogFilterOption('72', 'AV OPEN 2015 企画部門'),
            CatalogFilterOption('73', 'AV OPEN 2015 乙女部門'),
            CatalogFilterOption('74', 'AV OPEN 2015 素人部門'),
            CatalogFilterOption('75', 'AV OPEN 2015 SM/ハード部門'),
            CatalogFilterOption('76', 'AV OPEN 2015 女優部門'),
            CatalogFilterOption('7k', 'AVOPEN2016人妻・熟女部門'),
            CatalogFilterOption('7l', 'AVOPEN2016企画部門'),
            CatalogFilterOption('7m', 'AVOPEN2016ハード部門'),
            CatalogFilterOption('7n', 'AVOPEN2016マニア・フェチ部門'),
            CatalogFilterOption('7o', 'AVOPEN2016乙女部門'),
            CatalogFilterOption('7p', 'AVOPEN2016女優部門'),
            CatalogFilterOption('7q', 'AVOPEN2016ドラマ・ドキュメンタリー部門'),
            CatalogFilterOption('7r', 'AVOPEN2016素人部門'),
            CatalogFilterOption('7s', 'AVOPEN2016バラエティ部門'),
            CatalogFilterOption('7x', 'VR専用'),
            CatalogFilterOption('7y', '堵嘴·喜劇'),
            CatalogFilterOption('7z', '幻想'),
            CatalogFilterOption('80', '性別轉型·女性化'),
            CatalogFilterOption('81', '為智能手機推薦垂直視頻'),
            CatalogFilterOption('82', '設置項目'),
            CatalogFilterOption('83', '迷你係列'),
            CatalogFilterOption('84', '體驗懺悔'),
            CatalogFilterOption('85', '黑暗系統'),
          ]),
          CatalogFilterGroup('genre-其他', '其他', [
            CatalogFilterOption('', '全部'),
            CatalogFilterOption('dx', 'オナサポ'),
            CatalogFilterOption('dy', 'アスリート'),
            CatalogFilterOption('dz', '覆面・マスク'),
            CatalogFilterOption('e0', 'ハイクオリティVR'),
            CatalogFilterOption('e1', 'ヘルス・ソープ'),
            CatalogFilterOption('e2', 'ホテル'),
            CatalogFilterOption('e3', 'アクメ・オーガズム'),
            CatalogFilterOption('e4', '花嫁'),
            CatalogFilterOption('e5', 'デート'),
            CatalogFilterOption('e6', '軟体'),
            CatalogFilterOption('e7', '娘・養女'),
            CatalogFilterOption('e8', 'スパンキング'),
            CatalogFilterOption('e9', 'スワッピング・夫婦交換'),
            CatalogFilterOption('ea', '部下・同僚'),
            CatalogFilterOption('eb', '旅行'),
            CatalogFilterOption('ec', '胸チラ'),
            CatalogFilterOption('ed', 'バック'),
            CatalogFilterOption('ee', 'エロス'),
            CatalogFilterOption('ef', '男の潮吹き'),
            CatalogFilterOption('eg', '女上司'),
            CatalogFilterOption('eh', 'セクシー'),
            CatalogFilterOption('ei', '受付嬢'),
            CatalogFilterOption('ej', 'ノーブラ'),
            CatalogFilterOption('ek', '白目・失神'),
            CatalogFilterOption('el', 'M女'),
            CatalogFilterOption('em', '女王様'),
            CatalogFilterOption('en', 'ノーパン'),
            CatalogFilterOption('eo', 'セレブ'),
            CatalogFilterOption('ep', '病院・クリニック'),
            CatalogFilterOption('eq', '面接'),
            CatalogFilterOption('er', 'お風呂'),
            CatalogFilterOption('es', '叔母さん'),
            CatalogFilterOption('et', '罵倒'),
            CatalogFilterOption('eu', 'お爺ちゃん'),
            CatalogFilterOption('ev', '逆レイプ'),
            CatalogFilterOption('ew', 'ディルド'),
            CatalogFilterOption('ex', 'ヨガ'),
            CatalogFilterOption('ey', '飲み会・合コン'),
            CatalogFilterOption('ez', '部活・マネージャー'),
            CatalogFilterOption('f0', 'お婆ちゃん'),
            CatalogFilterOption('f1', 'ビジネススーツ'),
            CatalogFilterOption('f2', 'チアガール'),
            CatalogFilterOption('f3', 'ママ友'),
            CatalogFilterOption('f4', 'エマニエル'),
            CatalogFilterOption('f5', '妄想族'),
            CatalogFilterOption('f6', '蝋燭'),
            CatalogFilterOption('f7', '鼻フック'),
            CatalogFilterOption('f8', '放置'),
            CatalogFilterOption('f9', 'サンプル動画'),
            CatalogFilterOption('fa', 'サイコ・スリラー'),
            CatalogFilterOption('fb', 'ラブコメ'),
            CatalogFilterOption('fc', 'オタク'),
            CatalogFilterOption('fd', '4K'),
            CatalogFilterOption('fe', '福袋'),
            CatalogFilterOption('ff', '玩具責め'),
            CatalogFilterOption('fj', '女優'),
            CatalogFilterOption('fl', 'お掃除フェラ'),
            CatalogFilterOption('fn', '筆おろし'),
            CatalogFilterOption('fq', '美脚'),
            CatalogFilterOption('ft', '美尻'),
            CatalogFilterOption('fu', 'フェチ'),
            CatalogFilterOption('fw', '羞恥プレイ'),
            CatalogFilterOption('fx', '逆ナンパ'),
            CatalogFilterOption('fy', '着衣'),
            CatalogFilterOption('g0', '誘惑'),
            CatalogFilterOption('g1', 'チラリズム'),
            CatalogFilterOption('g2', '写真集'),
            CatalogFilterOption('g3', '書籍版'),
            CatalogFilterOption('g4', 'SM拘束'),
            CatalogFilterOption('g6', 'ドキュメント'),
            CatalogFilterOption('g9', 'グッズ'),
            CatalogFilterOption('ga', 'Tシャツ'),
            CatalogFilterOption('gb', '失禁'),
            CatalogFilterOption('gc', 'オナホール'),
            CatalogFilterOption('gd', 'カップホール'),
            CatalogFilterOption('ge', '非貫通'),
            CatalogFilterOption('gf', 'ローション付き'),
            CatalogFilterOption('gh', '配信専用'),
            CatalogFilterOption('gi', '官能小説'),
            CatalogFilterOption('gj', 'CD'),
            CatalogFilterOption('gk', '生挿入'),
            CatalogFilterOption('gl', '風俗'),
            CatalogFilterOption('gm', '外国人'),
            CatalogFilterOption('gn', '淫語責め'),
            CatalogFilterOption('go', 'アナルファック'),
            CatalogFilterOption('gp', '脚コキ'),
            CatalogFilterOption('gq', 'オイルプレイ'),
            CatalogFilterOption('gr', 'キャバ嬢'),
            CatalogFilterOption('gs', '調教'),
            CatalogFilterOption('gt', 'ローション・オイル'),
            CatalogFilterOption('gu', '媚薬'),
            CatalogFilterOption('gv', '顔面騎乗位'),
            CatalogFilterOption('gw', '微乳'),
            CatalogFilterOption('gx', 'デカチン'),
            CatalogFilterOption('gy', '3P、4P'),
            CatalogFilterOption('gz', '野外'),
            CatalogFilterOption('h0', '露出'),
            CatalogFilterOption('h1', 'レイプ'),
            CatalogFilterOption('h2', 'ベスト、総集編'),
            CatalogFilterOption('h3', 'マジックミラー号'),
            CatalogFilterOption('h4', '看護師'),
            CatalogFilterOption('h5', 'アイドル'),
            CatalogFilterOption('h6', '妹'),
            CatalogFilterOption('h7', 'スクール水着'),
            CatalogFilterOption('h8', 'デリヘル'),
            CatalogFilterOption('h9', '凌辱'),
            CatalogFilterOption('ha', '童貞モノ'),
            CatalogFilterOption('hb', 'ブルマ'),
            CatalogFilterOption('hc', 'ホテヘル'),
            CatalogFilterOption('hd', '縛り'),
            CatalogFilterOption('he', 'ロリータ'),
            CatalogFilterOption('hf', 'ミニスカート'),
            CatalogFilterOption('hg', '尻'),
            CatalogFilterOption('hh', '奴隷'),
            CatalogFilterOption('hi', '芸能人'),
            CatalogFilterOption('hj', '下着'),
            CatalogFilterOption('hk', '母親'),
            CatalogFilterOption('hl', '湯'),
            CatalogFilterOption('hm', '教師'),
            CatalogFilterOption('hn', 'ストッキング'),
            CatalogFilterOption('ho', '電車、バス'),
            CatalogFilterOption('hp', '健康診断'),
            CatalogFilterOption('hq', '野球拳'),
            CatalogFilterOption('hr', '浴衣'),
            CatalogFilterOption('hs', '爆乳'),
            CatalogFilterOption('ht', 'ソープ'),
            CatalogFilterOption('hu', 'スワッピング'),
            CatalogFilterOption('hv', 'メガネ'),
            CatalogFilterOption('hw', '素股'),
            CatalogFilterOption('hx', 'ドリンク'),
            CatalogFilterOption('hy', 'フルハイビジョン(FHD)'),
            CatalogFilterOption('hz', '三十路'),
            CatalogFilterOption('i0', '羞恥・辱め'),
            CatalogFilterOption('i1', 'パンチラモノ'),
            CatalogFilterOption('i2', '放尿・失禁'),
            CatalogFilterOption('i3', '五十路'),
            CatalogFilterOption('i4', 'ショートヘアー'),
            CatalogFilterOption('i5', '着物・浴衣'),
            CatalogFilterOption('i6', '清楚'),
            CatalogFilterOption('i7', '四十路'),
            CatalogFilterOption('i8', 'VR'),
            CatalogFilterOption('i9', 'オモチャ'),
            CatalogFilterOption('ia', 'エステ・マッサージ'),
            CatalogFilterOption('ib', 'Gカップ'),
            CatalogFilterOption('ic', '目隠し'),
            CatalogFilterOption('id', 'ドラッグ・媚薬'),
            CatalogFilterOption('ie', '六十路'),
            CatalogFilterOption('if', '淫語モノ'),
            CatalogFilterOption('ig', '口内発射'),
            CatalogFilterOption('ih', '童顔'),
            CatalogFilterOption('ii', 'スチュワーデス・CA'),
            CatalogFilterOption('ij', 'Dカップ'),
            CatalogFilterOption('ik', '美熟女'),
            CatalogFilterOption('il', 'MGSだけのおまけ映像付き'),
            CatalogFilterOption('im', '手マン'),
            CatalogFilterOption('in', 'パンストモノ'),
            CatalogFilterOption('io', 'フェラモノ'),
            CatalogFilterOption('ip', '性教育'),
            CatalogFilterOption('iq', 'HowTo'),
            CatalogFilterOption('ir', 'MGS限定特典映像'),
            CatalogFilterOption('is', '寝取り･寝取られ'),
            CatalogFilterOption('it', 'Eカップ'),
            CatalogFilterOption('iu', 'Fカップ'),
            CatalogFilterOption('iv', 'ロングヘアー'),
            CatalogFilterOption('iw', '黒髪'),
            CatalogFilterOption('ix', 'ショートヘア'),
            CatalogFilterOption('iy', '金髪'),
            CatalogFilterOption('iz', '茶髪'),
            CatalogFilterOption('j0', '女子高生'),
            CatalogFilterOption('j1', 'ハーフ'),
            CatalogFilterOption('j2', '金髪・ブロンド'),
            CatalogFilterOption('j3', '初撮り'),
            CatalogFilterOption('j4', '介護'),
            CatalogFilterOption('j5', 'Hカップ'),
            CatalogFilterOption('j6', '期間限定販売'),
            CatalogFilterOption('j7', '多人数'),
            CatalogFilterOption('j8', '風俗嬢'),
            CatalogFilterOption('j9', 'PICKUP素人'),
            CatalogFilterOption('ja', 'オイル・ローション'),
            CatalogFilterOption('jb', '8KVR'),
            CatalogFilterOption('jc', 'プレステージ20周年特別企画'),
            CatalogFilterOption('jd', '口内射精'),
            CatalogFilterOption('je', '美女'),
            CatalogFilterOption('jf', 'MGSだけの特典映像付'),
            CatalogFilterOption('jg', '色白'),
            CatalogFilterOption('jh', '総集編・ベスト'),
            CatalogFilterOption('ji', '近●相●'),
            CatalogFilterOption('jj', 'ハイビジョン(HD)'),
            CatalogFilterOption('jk', '配信専用素人'),
            CatalogFilterOption('jl', '台湾モデル'),
            CatalogFilterOption('jm', 'ショートカット'),
            CatalogFilterOption('jn', '巨乳'),
            CatalogFilterOption('jo', '清楚'),
            CatalogFilterOption('jp', 'お姉さん'),
            CatalogFilterOption('jq', '長身'),
            CatalogFilterOption('jr', 'ギャル'),
            CatalogFilterOption('js', '美乳'),
            CatalogFilterOption('jt', 'パイパン'),
            CatalogFilterOption('ju', 'スレンダー'),
            CatalogFilterOption('jv', '貧乳・微乳'),
            CatalogFilterOption('jw', 'ミニ系'),
            CatalogFilterOption('jx', '小柄'),
            CatalogFilterOption('jy', 'くびれ'),
            CatalogFilterOption('jz', 'ぽっちゃり'),
            CatalogFilterOption('k0', '黒髪'),
            CatalogFilterOption('k1', '色白'),
            CatalogFilterOption('k2', '金髪'),
            CatalogFilterOption('k3', '茶髪'),
            CatalogFilterOption('k4', '美脚'),
            CatalogFilterOption('k5', 'ロングヘアー'),
            CatalogFilterOption('k6', '外国人'),
            CatalogFilterOption('k7', 'ショートヘアー'),
            CatalogFilterOption('k8', 'お嬢様・令嬢'),
            CatalogFilterOption('k9', 'ミディアムヘアー'),
            CatalogFilterOption('ka', 'AI生成作品'),
            CatalogFilterOption('kb', '個人撮影'),
            CatalogFilterOption('kc', 'アナルセックス（男の娘）'),
            CatalogFilterOption('hd', '高清'),
          ]),
        ]
      : const [
          _javbusSortGroup,
          CatalogFilterGroup('genre-主題', '主題', [
            CatalogFilterOption('', '全部'),
            CatalogFilterOption('hd', '高清'),
            CatalogFilterOption('sub', '字幕'),
            CatalogFilterOption('1bc', '推薦作品'),
            CatalogFilterOption('yz', '通姦'),
            CatalogFilterOption('3q', '淋浴'),
            CatalogFilterOption('8q', '舌頭'),
            CatalogFilterOption('ap', '下流'),
            CatalogFilterOption('8y', '敏感'),
            CatalogFilterOption('29', '變態'),
            CatalogFilterOption('8w', '願望'),
            CatalogFilterOption('au', '慾求不滿'),
            CatalogFilterOption('nc', '服侍'),
            CatalogFilterOption('ee', '外遇'),
            CatalogFilterOption('19o', '訪問'),
            CatalogFilterOption('7z', '性伴侶'),
            CatalogFilterOption('bk', '保守'),
            CatalogFilterOption('17g', '購物'),
            CatalogFilterOption('6p', '誘惑'),
            CatalogFilterOption('eu', '出差'),
            CatalogFilterOption('xx', '煩惱'),
            CatalogFilterOption('jm', '主動'),
            CatalogFilterOption('vr', '再會'),
            CatalogFilterOption('bd', '戀物癖'),
            CatalogFilterOption('vn', '問題'),
            CatalogFilterOption('164', '騙奸'),
            CatalogFilterOption('ui', '鬼混'),
            CatalogFilterOption('u4', '高手'),
            CatalogFilterOption('1cu', '順從'),
            CatalogFilterOption('v6', '密會'),
            CatalogFilterOption('sb', '做家務'),
            CatalogFilterOption('y2', '秘密'),
            CatalogFilterOption('pm', '送貨上門'),
            CatalogFilterOption('e5', '壓力'),
            CatalogFilterOption('t9', '處女作'),
            CatalogFilterOption('1cw', '淫語'),
            CatalogFilterOption('gc', '問卷'),
            CatalogFilterOption('wd', '住一宿'),
            CatalogFilterOption('12d', '眼淚'),
            CatalogFilterOption('7d', '跪求'),
            CatalogFilterOption('7g', '求職'),
            CatalogFilterOption('8i', '婚禮'),
            CatalogFilterOption('gre001', '第一視角'),
            CatalogFilterOption('gre002', '洗澡'),
            CatalogFilterOption('gre003', '首次'),
            CatalogFilterOption('gre004', '劇情'),
            CatalogFilterOption('gre005', '約會'),
            CatalogFilterOption('gre006', '實拍'),
            CatalogFilterOption('gre007', '同性戀'),
            CatalogFilterOption('gre008', '幻想'),
            CatalogFilterOption('gre009', '淫蕩'),
            CatalogFilterOption('gre010', '旅行'),
            CatalogFilterOption('gre011', '面試'),
            CatalogFilterOption('gre012', '喝酒'),
            CatalogFilterOption('gre013', '尖叫'),
            CatalogFilterOption('gre014', '新年'),
            CatalogFilterOption('gre015', '借款'),
            CatalogFilterOption('gre016', '不忠'),
            CatalogFilterOption('gre017', '檢查'),
            CatalogFilterOption('gre018', '羞恥'),
            CatalogFilterOption('gre019', '勾引'),
            CatalogFilterOption('gre020', '新人'),
            CatalogFilterOption('gre021', '推銷'),
            CatalogFilterOption('gre153', 'ブルマ'),
          ]),
          CatalogFilterGroup('genre-角色', '角色', [
            CatalogFilterOption('', '全部'),
            CatalogFilterOption('c', 'AV女優'),
            CatalogFilterOption('2r', '情人'),
            CatalogFilterOption('yg', '丈夫'),
            CatalogFilterOption('3', '辣妹'),
            CatalogFilterOption('1av', 'S級女優'),
            CatalogFilterOption('18', '白領'),
            CatalogFilterOption('1y', '偶像'),
            CatalogFilterOption('wc', '兒子'),
            CatalogFilterOption('13', '女僕'),
            CatalogFilterOption('jk', '老師'),
            CatalogFilterOption('bm', '夫婦'),
            CatalogFilterOption('r5', '保健室'),
            CatalogFilterOption('18t', '朋友'),
            CatalogFilterOption('mr', '工作人員'),
            CatalogFilterOption('o4', '明星'),
            CatalogFilterOption('m8', '同事'),
            CatalogFilterOption('11x', '面具男'),
            CatalogFilterOption('43', '上司'),
            CatalogFilterOption('165', '睡眠系'),
            CatalogFilterOption('1a1', '奶奶'),
            CatalogFilterOption('12r', '播音員'),
            CatalogFilterOption('pk', '鄰居'),
            CatalogFilterOption('1co', '親人'),
            CatalogFilterOption('48', '店員'),
            CatalogFilterOption('9a', '魔女'),
            CatalogFilterOption('3r', '視訊小姐'),
            CatalogFilterOption('5d', '大學生'),
            CatalogFilterOption('ok', '寡婦'),
            CatalogFilterOption('ad', '小姐'),
            CatalogFilterOption('ct', '秘書'),
            CatalogFilterOption('2e', '人妖'),
            CatalogFilterOption('1d3', '啦啦隊'),
            CatalogFilterOption('8d', '美容師'),
            CatalogFilterOption('sv', '岳母'),
            CatalogFilterOption('1bx', '警察'),
            CatalogFilterOption('gre022', '熟女'),
            CatalogFilterOption('gre023', '素人'),
            CatalogFilterOption('gre024', '人妻'),
            CatalogFilterOption('gre025', '痴女'),
            CatalogFilterOption('gre026', '角色扮演'),
            CatalogFilterOption('gre027', '蘿莉'),
            CatalogFilterOption('gre028', '姐姐'),
            CatalogFilterOption('gre029', '模特'),
            CatalogFilterOption('gre030', '教師'),
            CatalogFilterOption('gre031', '學生'),
            CatalogFilterOption('gre032', '少女'),
            CatalogFilterOption('gre033', '新手'),
            CatalogFilterOption('gre034', '男友'),
            CatalogFilterOption('gre035', '護士'),
            CatalogFilterOption('gre036', '媽媽'),
            CatalogFilterOption('gre037', '主婦'),
            CatalogFilterOption('gre038', '孕婦'),
            CatalogFilterOption('gre039', '女教師'),
            CatalogFilterOption('gre040', '年輕人妻'),
            CatalogFilterOption('gre041', '職員'),
            CatalogFilterOption('gre042', '看護'),
            CatalogFilterOption('gre043', '外觀相似'),
            CatalogFilterOption('gre044', '色狼'),
            CatalogFilterOption('gre045', '醫生'),
            CatalogFilterOption('gre046', '新婚'),
            CatalogFilterOption('gre047', '黑人'),
            CatalogFilterOption('gre048', '空中小姐'),
            CatalogFilterOption('gre155', '運動系'),
            CatalogFilterOption('gre158', '女王'),
            CatalogFilterOption('gre159', '西裝'),
            CatalogFilterOption('gre160', '旗袍'),
            CatalogFilterOption('gre161', '兔女郎'),
            CatalogFilterOption('gre163', '白人'),
          ]),
          CatalogFilterGroup('genre-服裝', '服裝', [
            CatalogFilterOption('', '全部'),
            CatalogFilterOption('2', '制服'),
            CatalogFilterOption('5x', '內衣'),
            CatalogFilterOption('19t', '休閒裝'),
            CatalogFilterOption('gv', '水手服'),
            CatalogFilterOption('mx', '全裸'),
            CatalogFilterOption('cd', '不穿內褲'),
            CatalogFilterOption('3i', '和服'),
            CatalogFilterOption('ce', '不戴胸罩'),
            CatalogFilterOption('16w', '連衣裙'),
            CatalogFilterOption('17y', '打底褲'),
            CatalogFilterOption('jg', '緊身衣'),
            CatalogFilterOption('qm', '客人'),
            CatalogFilterOption('f8', '晚禮服'),
            CatalogFilterOption('ab', '治癒系'),
            CatalogFilterOption('88', '大衣'),
            CatalogFilterOption('1di', '裸體襪子'),
            CatalogFilterOption('wz', '絲帶'),
            CatalogFilterOption('14', '睡衣'),
            CatalogFilterOption('f7', '面具'),
            CatalogFilterOption('17h', '牛仔褲'),
            CatalogFilterOption('du', '喪服'),
            CatalogFilterOption('hm', '極小比基尼'),
            CatalogFilterOption('1dp', '混血'),
            CatalogFilterOption('vx', '毛衣'),
            CatalogFilterOption('1bu', '頸鏈'),
            CatalogFilterOption('17i', '短褲'),
            CatalogFilterOption('gre049', '美人'),
            CatalogFilterOption('gre050', '連褲襪'),
            CatalogFilterOption('gre051', '裙子'),
            CatalogFilterOption('gre052', '浴衣和服'),
            CatalogFilterOption('gre053', '泳衣'),
            CatalogFilterOption('gre054', '網襪'),
            CatalogFilterOption('gre055', '眼罩'),
            CatalogFilterOption('gre056', '圍裙'),
            CatalogFilterOption('gre057', '比基尼'),
            CatalogFilterOption('gre058', '情趣內衣'),
            CatalogFilterOption('gre059', '迷你裙'),
            CatalogFilterOption('gre060', '套裝'),
            CatalogFilterOption('gre061', '眼鏡'),
            CatalogFilterOption('gre062', '丁字褲'),
            CatalogFilterOption('gre063', '陽具腰帶'),
            CatalogFilterOption('gre156', '男装'),
            CatalogFilterOption('gre157', '襪'),
          ]),
          CatalogFilterGroup('genre-體型', '體型', [
            CatalogFilterOption('', '全部'),
            CatalogFilterOption('1da', '美肌'),
            CatalogFilterOption('zc', '屁股'),
            CatalogFilterOption('bl', '美穴'),
            CatalogFilterOption('5g', '黑髮'),
            CatalogFilterOption('66', '嬌小'),
            CatalogFilterOption('wy', '曬痕'),
            CatalogFilterOption('5h', 'F罩杯'),
            CatalogFilterOption('3z', 'E罩杯'),
            CatalogFilterOption('9x', 'D罩杯'),
            CatalogFilterOption('4s', '素顏'),
            CatalogFilterOption('1dd', '貓眼'),
            CatalogFilterOption('1b4', '捲髮'),
            CatalogFilterOption('17s', '虎牙'),
            CatalogFilterOption('199', 'C罩杯'),
            CatalogFilterOption('mu', 'I罩杯'),
            CatalogFilterOption('gz', '小麥色'),
            CatalogFilterOption('i0', '大陰蒂'),
            CatalogFilterOption('gre064', '美乳'),
            CatalogFilterOption('gre065', '巨乳'),
            CatalogFilterOption('gre066', '豐滿'),
            CatalogFilterOption('gre067', '苗條'),
            CatalogFilterOption('gre068', '美臀'),
            CatalogFilterOption('gre069', '美腿'),
            CatalogFilterOption('gre070', '無毛'),
            CatalogFilterOption('gre071', '美白'),
            CatalogFilterOption('gre072', '微乳'),
            CatalogFilterOption('gre073', '性感'),
            CatalogFilterOption('gre074', '高個子'),
            CatalogFilterOption('gre075', '爆乳'),
            CatalogFilterOption('gre076', 'G罩杯'),
            CatalogFilterOption('gre077', '多毛'),
            CatalogFilterOption('gre078', '巨臀'),
            CatalogFilterOption('gre079', '軟體'),
            CatalogFilterOption('gre080', '巨大陽具'),
            CatalogFilterOption('gre081', '長發'),
            CatalogFilterOption('gre082', 'H罩杯'),
          ]),
          CatalogFilterGroup('genre-行為', '行為', [
            CatalogFilterOption('', '全部'),
            CatalogFilterOption('i', '舔陰'),
            CatalogFilterOption('34', '電動陽具'),
            CatalogFilterOption('3x', '淫亂'),
            CatalogFilterOption('11a', '射在外陰'),
            CatalogFilterOption('c2', '猛烈'),
            CatalogFilterOption('v4', '後入內射'),
            CatalogFilterOption('5u', '足交'),
            CatalogFilterOption('11e', '射在胸部'),
            CatalogFilterOption('uc', '側位內射'),
            CatalogFilterOption('14w', '射在腹部'),
            CatalogFilterOption('141', '騎乘內射'),
            CatalogFilterOption('110', '射在頭髮'),
            CatalogFilterOption('kp', '母乳'),
            CatalogFilterOption('tc', '站立姿勢'),
            CatalogFilterOption('kv', '肛射'),
            CatalogFilterOption('10p', '陰道擴張'),
            CatalogFilterOption('12p', '內射觀察'),
            CatalogFilterOption('124', '射在大腿'),
            CatalogFilterOption('11p', '精液流出'),
            CatalogFilterOption('13a', '射在屁股'),
            CatalogFilterOption('134', '內射潮吹'),
            CatalogFilterOption('12x', '首次肛交'),
            CatalogFilterOption('128', '射在衣服上'),
            CatalogFilterOption('14d', '首次內射'),
            CatalogFilterOption('2c', '早洩'),
            CatalogFilterOption('12l', '翻白眼'),
            CatalogFilterOption('13r', '舔腳'),
            CatalogFilterOption('14v', '喝尿'),
            CatalogFilterOption('gre083', '口交'),
            CatalogFilterOption('gre084', '內射'),
            CatalogFilterOption('gre085', '自慰'),
            CatalogFilterOption('gre086', '後入'),
            CatalogFilterOption('gre087', '騎乘位'),
            CatalogFilterOption('gre088', '顏射'),
            CatalogFilterOption('gre089', '口內射精'),
            CatalogFilterOption('gre090', '手淫'),
            CatalogFilterOption('gre091', '潮吹'),
            CatalogFilterOption('gre092', '輪姦'),
            CatalogFilterOption('gre093', '亂交'),
            CatalogFilterOption('gre094', '乳交'),
            CatalogFilterOption('gre095', '小便'),
            CatalogFilterOption('gre096', '吸精'),
            CatalogFilterOption('gre097', '深膚色'),
            CatalogFilterOption('gre098', '指法'),
            CatalogFilterOption('gre099', '騎在臉上'),
            CatalogFilterOption('gre100', '連續內射'),
            CatalogFilterOption('gre101', '打樁機'),
            CatalogFilterOption('gre102', '肛交'),
            CatalogFilterOption('gre103', '吞精'),
            CatalogFilterOption('gre104', '鴨嘴'),
            CatalogFilterOption('gre105', '打飛機'),
            CatalogFilterOption('gre106', '剃毛'),
            CatalogFilterOption('gre107', '站立位'),
            CatalogFilterOption('gre108', '高潮'),
            CatalogFilterOption('gre109', '二穴同入'),
            CatalogFilterOption('gre110', '舔肛'),
            CatalogFilterOption('gre111', '多人口交'),
            CatalogFilterOption('gre112', '痙攣'),
            CatalogFilterOption('gre113', '玩弄肛門'),
            CatalogFilterOption('gre114', '立即口交'),
            CatalogFilterOption('gre115', '舔蛋蛋'),
            CatalogFilterOption('gre116', '口射'),
            CatalogFilterOption('gre117', '陰屁'),
            CatalogFilterOption('gre118', '失禁'),
            CatalogFilterOption('gre119', '大量潮吹'),
            CatalogFilterOption('gre154', '69'),
          ]),
          CatalogFilterGroup('genre-玩法', '玩法', [
            CatalogFilterOption('', '全部'),
            CatalogFilterOption('6', '振動'),
            CatalogFilterOption('1o', '淫語'),
            CatalogFilterOption('w', '搭訕'),
            CatalogFilterOption('28', '奴役'),
            CatalogFilterOption('10u', '打屁股'),
            CatalogFilterOption('1c2', '潤滑油'),
            CatalogFilterOption('6w', '按摩'),
            CatalogFilterOption('iz', '散步'),
            CatalogFilterOption('117', '扯破連褲襪'),
            CatalogFilterOption('zk', '手銬'),
            CatalogFilterOption('22', '束縛'),
            CatalogFilterOption('6t', '調教'),
            CatalogFilterOption('62', '假陽具'),
            CatalogFilterOption('wo', '變態遊戲'),
            CatalogFilterOption('8e', '注視'),
            CatalogFilterOption('161', '蠟燭'),
            CatalogFilterOption('12u', '電鑽'),
            CatalogFilterOption('kr', '亂搞'),
            CatalogFilterOption('b6', '摩擦'),
            CatalogFilterOption('yk', '項圈'),
            CatalogFilterOption('sl', '繩子'),
            CatalogFilterOption('10w', '灌腸'),
            CatalogFilterOption('162', '監禁'),
            CatalogFilterOption('2g', '車震'),
            CatalogFilterOption('15z', '鞭打'),
            CatalogFilterOption('11i', '懸掛'),
            CatalogFilterOption('1cv', '喝口水'),
            CatalogFilterOption('11s', '精液塗抹'),
            CatalogFilterOption('12a', '舔耳朵'),
            CatalogFilterOption('14l', '女體盛'),
            CatalogFilterOption('rk', '便利店'),
            CatalogFilterOption('11l', '插兩根'),
            CatalogFilterOption('125', '開口器'),
            CatalogFilterOption('we', '暴露'),
            CatalogFilterOption('122', '陰道放入食物'),
            CatalogFilterOption('10q', '大便'),
            CatalogFilterOption('1b8', '經期'),
            CatalogFilterOption('m3', '惡作劇'),
            CatalogFilterOption('gre120', '電動按摩器'),
            CatalogFilterOption('gre121', '凌辱'),
            CatalogFilterOption('gre122', '玩具'),
            CatalogFilterOption('gre123', '露出'),
            CatalogFilterOption('gre124', '肛門'),
            CatalogFilterOption('gre125', '拘束'),
            CatalogFilterOption('gre126', '多P'),
            CatalogFilterOption('gre127', '潤滑劑'),
            CatalogFilterOption('gre128', '攝影'),
            CatalogFilterOption('gre129', '野外'),
            CatalogFilterOption('gre130', '陰道觀察'),
            CatalogFilterOption('gre131', 'SM'),
            CatalogFilterOption('gre132', '灌入精液'),
            CatalogFilterOption('gre133', '受虐'),
            CatalogFilterOption('gre134', '綁縛'),
            CatalogFilterOption('gre135', '偷拍'),
            CatalogFilterOption('gre136', '異物插入'),
            CatalogFilterOption('gre137', '電話'),
            CatalogFilterOption('gre138', '公寓'),
            CatalogFilterOption('gre139', '遠程操作'),
            CatalogFilterOption('gre140', '偷窺'),
            CatalogFilterOption('gre141', '踩踏'),
            CatalogFilterOption('gre164', '無套'),
          ]),
          CatalogFilterGroup('genre-其他', '其他', [
            CatalogFilterOption('', '全部'),
            CatalogFilterOption('1z', '企劃物'),
            CatalogFilterOption('2a', '獨佔動畫'),
            CatalogFilterOption('1x', '10代'),
            CatalogFilterOption('1j', '1080p'),
            CatalogFilterOption('2d', '人氣系列'),
            CatalogFilterOption('1k', '60fps'),
            CatalogFilterOption('1f', '超VIP'),
            CatalogFilterOption('163', '投稿'),
            CatalogFilterOption('16', 'VIP'),
            CatalogFilterOption('102', '椅子'),
            CatalogFilterOption('3y', '風格出眾'),
            CatalogFilterOption('40', '首次作品'),
            CatalogFilterOption('178', '更衣室'),
            CatalogFilterOption('io', '下午'),
            CatalogFilterOption('1dg', 'KTV'),
            CatalogFilterOption('gre142', '白天'),
            CatalogFilterOption('gre143', '最佳合集'),
            CatalogFilterOption('gre162', 'VR'),
            CatalogFilterOption('gre165', '動漫'),
          ]),
          CatalogFilterGroup('genre-場景', '場景', [
            CatalogFilterOption('', '全部'),
            CatalogFilterOption('2o', '酒店'),
            CatalogFilterOption('6e', '密室'),
            CatalogFilterOption('30', '車'),
            CatalogFilterOption('103', '床'),
            CatalogFilterOption('140', '陽台'),
            CatalogFilterOption('4m', '公園'),
            CatalogFilterOption('e7', '家中'),
            CatalogFilterOption('o8', '公交車'),
            CatalogFilterOption('4z', '公司'),
            CatalogFilterOption('po', '門口'),
            CatalogFilterOption('he', '附近'),
            CatalogFilterOption('7k', '學校'),
            CatalogFilterOption('59', '辦公室'),
            CatalogFilterOption('wj', '樓梯'),
            CatalogFilterOption('zu', '住宅'),
            CatalogFilterOption('zj', '公共廁所'),
            CatalogFilterOption('7w', '旅館'),
            CatalogFilterOption('7j', '教室'),
            CatalogFilterOption('h1', '廚房'),
            CatalogFilterOption('x4', '桌子'),
            CatalogFilterOption('hb', '大街'),
            CatalogFilterOption('fz', '農村'),
            CatalogFilterOption('6f', '和室'),
            CatalogFilterOption('13k', '地下室'),
            CatalogFilterOption('11w', '牢籠'),
            CatalogFilterOption('wh', '屋頂'),
            CatalogFilterOption('3a', '游泳池'),
            CatalogFilterOption('5e', '電梯'),
            CatalogFilterOption('vf', '拍攝現場'),
            CatalogFilterOption('9p', '別墅'),
            CatalogFilterOption('gre144', '房間'),
            CatalogFilterOption('gre145', '愛情旅館'),
            CatalogFilterOption('gre146', '車內'),
            CatalogFilterOption('gre147', '沙發'),
            CatalogFilterOption('gre148', '浴室'),
            CatalogFilterOption('gre149', '廁所'),
            CatalogFilterOption('gre150', '溫泉'),
            CatalogFilterOption('gre151', '醫院'),
            CatalogFilterOption('gre152', '榻榻米'),
            CatalogFilterOption('hd', '高清'),
          ]),
        ];
  // 年份／時長排喺排序之後、類別組之前，登入後先出。
  return [groups.first, ...loginGroups, ...groups.skip(1)];
}

bool _isGenreGroup(String groupId) => groupId.startsWith('genre-');

/// 篩選揀選互斥規則：一次只揀一個類別，揀新類別清走其他
/// 類別組；排序組獨立，揀類別唔清排序、揀排序唔清類別。
/// 回傳新 map。
Map<String, String> javbusApplyPick(
  Map<String, String> picks,
  String groupId,
  String optionId,
) {
  final next = {...picks, groupId: optionId};
  if (_isGenreGroup(groupId) && optionId.isNotEmpty) {
    for (final key in next.keys.toList()) {
      if (key != groupId && _isGenreGroup(key)) next[key] = '';
    }
    // 類別行 JavBus genre 頁，年份／時長行 JavDB /tags，
    // 兩邊唔可以組合：揀類別清走年份／時長。
    next['year'] = '';
    next['duration'] = '';
  }
  if ((groupId == 'year' || groupId == 'duration') && optionId.isNotEmpty) {
    // 揀年份／時長清走類別（理由同上）；年份同時長可組合。
    for (final key in next.keys.toList()) {
      if (_isGenreGroup(key)) next[key] = '';
    }
  }
  return next;
}

/// 篩選 picks -> catalog category：揀咗類別行 genre:<id>／
/// uncensored-genre:<id>，冇揀行有碼／無碼基本列表；揀咗
/// 發布日期排序加 |date 後綴（有碼基本列表核心行 JavDB
/// vst=1 真排序，類別／無碼核心盡量帶參數、UI 再本地按
/// 日期排已載入項保證效果）。
String javbusCatalogCategory(
  JavbusListKind kind, {
  Map<String, String> picks = const {},
}) {
  final flags = <String>[
    if ((picks['year'] ?? '').isNotEmpty) 'year=${picks['year']}',
    if ((picks['duration'] ?? '').isNotEmpty) 'dur=${picks['duration']}',
    if (picks['sort'] == 'date') 'date',
  ];
  final suffix = flags.isEmpty ? '' : '|${flags.join('+')}';
  for (final entry in picks.entries) {
    if (_isGenreGroup(entry.key) && entry.value.isNotEmpty) {
      return (kind == JavbusListKind.uncensored
              ? 'uncensored-genre:${entry.value}'
              : 'genre:${entry.value}') +
          (picks['sort'] == 'date' ? '|date' : '');
    }
  }
  return switch (kind) {
        JavbusListKind.uncensored => 'uncensored',
        JavbusListKind.fc2 => 'fc2',
        JavbusListKind.censored => 'censored',
      } +
      suffix;
}

/// 已載入項按發布日期降序（本地排序後備：無碼／類別列表
/// 站方冇公開排序參數時用；日期空／唔啱格式排最後，同日
/// 保持原次序）。純函數，方便測試。
List<Drama> sortDramasByReleaseDate(List<Drama> items) {
  final indexed = [for (var i = 0; i < items.length; i++) (i, items[i])];
  indexed.sort((a, b) {
    final byDate = b.$2.onlineDate.compareTo(a.$2.onlineDate);
    return byDate != 0 ? byDate : a.$1.compareTo(b.$1);
  });
  return [for (final row in indexed) row.$2];
}

/// 內核取消讀取的錯誤（同 session 新請求取消舊請求／換源取消）：
/// 內部競態產物，唔係站源故障。UI 遇到要自動重試，唔好將
/// 「context canceled」英文原文顯示俾用戶。
bool javbusIsCancelledError(Object error) {
  final text = '$error'.toLowerCase();
  return text.contains('context canceled') ||
      text.contains('context cancelled') ||
      text.contains('cancelled') ||
      text.contains('canceled');
}

/// 日本AV可見門檻：只贊助（試用唔計）而且唔係綠色模式。
bool javbusVisible({required bool sponsored, required bool showAdultContent}) =>
    sponsored && showAdultContent;

/// 舊伺服器 entitlements 冇 sponsored 欄位時嘅 fallback：
/// 有成人權益而且唔喺試用期內，當係贊助。
bool sponsoredFallback({
  required bool adultUnlocked,
  required bool trialActive,
}) => adultUnlocked && !trialActive;

// ---- 底部欄收納 ----

/// 可收納嘅底部 tab（發現／我的固定唔收納）。
enum StowableTab { maccms, live, follow, javbus }

/// settings key（全域 settings，自動同步）。
String stowSettingKey(StowableTab tab) => switch (tab) {
  StowableTab.maccms => 'tabBarMaccms',
  StowableTab.live => 'tabBarLive',
  StowableTab.follow => 'tabBarFollow',
  StowableTab.javbus => 'tabBarJavbus',
};

/// 某 tab 係咪應該出現喺底部欄：本身可用（available）而且
/// 未被用戶收納（showInBar，預設 true）。
bool tabInBar({required bool available, required bool showInBar}) =>
    available && showInBar;

/// 某 tab 係咪應該喺「我的」頁出收納入口行：本身可用但被收納。
bool tabStowedEntry({required bool available, required bool showInBar}) =>
    available && !showInBar;

// ---- 番號配對（⇄ 跨模組同番號）----

/// 番號正規化：全形轉半形、去 dash／空格／底線／點、轉大寫。
/// ABC-123 ≡ ABC123 ≡ abc_123。
String normalizeCode(String code) {
  final buffer = StringBuffer();
  for (var i = 0; i < code.length; i++) {
    var unit = code.codeUnitAt(i);
    if (unit == 0x3000) unit = 0x20;
    if (unit >= 0xFF01 && unit <= 0xFF5E) unit -= 0xFEE0;
    final char = String.fromCharCode(unit);
    if (char == '-' ||
        char == '_' ||
        char == ' ' ||
        char == '.' ||
        char == '・' ||
        char == '·') {
      continue;
    }
    buffer.write(char);
  }
  return buffer.toString().toUpperCase();
}

/// [text] 入面係咪含正規化後嘅 [code]（番號前後唔可以黐住
/// 其他字母數字，避免 ABC-1234 誤配 ABC-123）。
bool textContainsCode(String text, String code) {
  final target = normalizeCode(code);
  if (target.isEmpty) return false;
  final haystack = normalizeCode(text);
  var from = 0;
  while (true) {
    final at = haystack.indexOf(target, from);
    if (at < 0) return false;
    final before = at == 0 ? '' : haystack[at - 1];
    final end = at + target.length;
    final after = end >= haystack.length ? '' : haystack[end];
    bool alnum(String c) => c.isNotEmpty && RegExp(r'[A-Z0-9]').hasMatch(c);
    if (!alnum(before) && !alnum(after)) return true;
    from = at + 1;
  }
}

/// 搜尋結果係咪嚴格配對番號：標題、badge、badges 或 remark
/// 含正規化番號先算。
bool dramaMatchesCode(Drama drama, String code) =>
    textContainsCode(drama.title, code) ||
    textContainsCode(drama.badge, code) ||
    textContainsCode(drama.remark, code) ||
    drama.badges.any((badge) => textContainsCode(badge, code));

/// 女優顯示名：只顯示第一個名（逗號／頓號前），別名唔喺列表
/// ／演員格／主演陣容／追劇格／搜尋結果出現，女優詳情 header
/// 先顯示全部。底層 title／匹配唔改，只係顯示層截取。
String actressDisplayName(String name) {
  final text = name.trim();
  final cut = text.indexOf(RegExp(r'[,，、]'));
  return (cut < 0 ? text : text.substring(0, cut)).trim();
}

/// 版本標籤顯示：模組 badges 同標題／badge／remark／category／
/// sourceId 字眼一齊判版本（無碼破解／去碼／中字等），判唔到
/// 先顯示「原版」。回傳未轉繁簡嘅原文，UI 用 zhContent。
///
/// 實測 7MMTV（2026-12-14，ABP-013／SSIS-001）：搜尋卡只有
/// title，冇 badges／badge／remark，標題亦冇版本字眼；版本寫
/// 喺 categoryName（去碼／有碼，Go 核心正規化入 drama.category，
/// chinese_content 嗰版 category 為空）同 sourceId 前綴
/// （reducing-mosaic_content／censored_content／
/// chinese_content）。之前只睇標題，成排誤標「原版」。
/// badges 只寫「原版」但其他欄位判到版本時，以判到嘅為準。
List<String> versionBadgeLabels(Drama drama) {
  // 全形英數／括號轉半形，ＨＤ、［破解］呢類都判到。
  String halfWidth(String text) => String.fromCharCodes([
    for (final unit in text.codeUnits)
      unit == 0x3000
          ? 0x20
          : (unit >= 0xFF01 && unit <= 0xFF5E ? unit - 0xFEE0 : unit),
  ]);
  final text = halfWidth(
    '${drama.title} ${drama.badge} ${drama.remark} ${drama.category}',
  );
  final sourceId = drama.sourceId.toLowerCase();
  final found = <String>[];
  void add(String label, List<String> keywords) {
    if (keywords.any(text.contains) && !found.contains(label)) {
      found.add(label);
    }
  }

  // 次序即顯示次序；「無碼破解」要排喺「無碼」之前判，
  // 唔好俾短字眼食咗長字眼。單字「破解」多數係劇情字眼
  // （實測 7MMTV 標題「破解自動上鎖」），只認版本語境：
  // 破解版／【破解】／[破解]／破解中字呢類。
  add('无码破解', [
    '无码破解',
    '無碼破解',
    '破解版',
    '【破解',
    '[破解',
    '（破解',
    '(破解',
    '破解】',
    '破解]',
    '破解中字',
    '破解中文',
  ]);
  add('去码', ['去码', '去碼', '去马赛克', '去馬賽克', '马赛克破坏', '馬賽克破壞']);
  if (sourceId.contains('reducing-mosaic') && !found.contains('去码')) {
    found.add('去码');
  }
  add('无码流出', ['无码流出', '無碼流出', '流出']);
  add('中文字幕', ['中文字幕', '中文翻译', '中文翻譯', '中字', '字幕版', '字幕']);
  if (sourceId.contains('chinese') && !found.contains('中文字幕')) {
    found.add('中文字幕');
  }
  // 「无码破解」已含无码意思，唔再疊加「无码」標籤。
  if (!found.contains('无码破解')) {
    add('无码', ['无码', '無碼', '无修正', '無修正', 'uncensored', 'Uncensored']);
  }
  if (sourceId.contains('uncensored') &&
      !found.contains('无码') &&
      !found.contains('无码破解')) {
    found.add('无码');
  }
  add('有码', ['有码', '有碼']);
  if (sourceId.contains('censored') &&
      !sourceId.contains('uncensored') &&
      !found.contains('有码')) {
    found.add('有码');
  }
  add('高清', ['高清', 'HD', '1080', '720']);
  // 模組 badges 原樣保留（「原版」除外：判到版本就唔好俾佢
  // 蓋過），判到而 badges 未有嘅版本標籤補喺後面，繁簡去重。
  final labels = <String>[];
  void push(String label) {
    final key = zhCanonical(label);
    if (labels.every((row) => zhCanonical(row) != key)) labels.add(label);
  }

  for (final badge in drama.badges) {
    final label = badge.trim();
    if (label.isNotEmpty && zhCanonical(label) != zhCanonical('原版')) {
      push(label);
    }
  }
  for (final label in found) {
    push(label);
  }
  return labels.isEmpty ? const ['原版'] : labels;
}

/// ⇄ 同番號搜尋快取 key：正規化番號＋參與搜尋嘅已安裝模組
/// 指紋（id／名／baseUrl，排序後組合，次序唔影響）。模組
/// 清單有增減／改名／換站址，key 即變、舊快取自動失效；
/// 同番號寫法唔同（ABP-013／abp013）共用同一份快取。
String codeVersionsCacheKey(String code, List<String> sourceFingerprints) {
  final sorted = [...sourceFingerprints]..sort();
  return '${normalizeCode(code)}|${sorted.join(',')}';
}

// ---- 詳情 refs / description 解析 ----

/// detail tags 編碼嘅一個參照：'genre|id|名' 等。
class JavbusRef {
  const JavbusRef({required this.kind, required this.id, required this.name});
  final String kind;
  final String id;
  final String name;

  /// catalogPage category；id 空（無連結）回 null，唔可撳。
  String? get category => id.isEmpty ? null : '$kind:$id';
}

JavbusRef? parseJavbusRef(String tag) {
  final parts = tag.split('|');
  if (parts.length < 3) return null;
  final kind = parts[0].trim();
  const kinds = {
    'genre',
    'studio',
    'label',
    'series',
    'director',
    'uncensored-genre',
    'uncensored-studio',
    'uncensored-label',
    'uncensored-series',
    'uncensored-director',
  };
  if (!kinds.contains(kind)) return null;
  final name = parts.sublist(2).join('|').trim();
  if (name.isEmpty) return null;
  return JavbusRef(kind: kind, id: parts[1].trim(), name: name);
}

List<JavbusRef> javbusRefs(List<String> tags) => [
  for (final tag in tags) ?parseJavbusRef(tag),
];

/// description 多行 '欄位: 值' 解析（保持次序）。
List<({String label, String value})> parseJavbusDescription(
  String description,
) {
  final rows = <({String label, String value})>[];
  for (final line in description.split('\n')) {
    final text = line.trim();
    if (text.isEmpty) continue;
    final at = text.indexOf(':');
    final fullAt = text.indexOf('：');
    final cut = at < 0 ? fullAt : (fullAt < 0 || at < fullAt ? at : fullAt);
    if (cut <= 0) {
      rows.add((label: '', value: text));
    } else {
      rows.add((
        label: text.substring(0, cut).trim(),
        value: text.substring(cut + 1).trim(),
      ));
    }
  }
  return rows;
}

/// 女優簡介緊湊排版：description 逐行「欄位: 值」配成兩欄行。
/// 已知欄位固定配對（生日／年齡、身高／罩杯、三圍一行、
/// 出生地／愛好，繁簡標籤都認）；其餘欄位保持原次序兩兩並排，
/// 值太長或者無標籤嘅獨佔一行。回傳每行 1–2 個欄位。
List<List<({String label, String value})>> actressBioRows(String description) {
  final fields = parseJavbusDescription(description);
  final used = List.filled(fields.length, false);
  int find(List<String> labels) {
    for (var i = 0; i < fields.length; i++) {
      if (!used[i] && labels.contains(fields[i].label.trim())) return i;
    }
    return -1;
  }

  final rows = <List<({String label, String value})>>[];
  const pairs = [
    (['生日'], ['年齡', '年龄']),
    (['身高'], ['罩杯']),
    (['三圍', '三围'], <String>[]),
    (['出生地'], ['愛好', '爱好']),
  ];
  for (final (leftLabels, rightLabels) in pairs) {
    final left = find(leftLabels);
    final right = rightLabels.isEmpty ? -1 : find(rightLabels);
    if (left < 0 && right < 0) continue;
    final row = <({String label, String value})>[];
    if (left >= 0) {
      used[left] = true;
      row.add(fields[left]);
    }
    if (right >= 0) {
      used[right] = true;
      row.add(fields[right]);
    }
    rows.add(row);
  }
  var pending = -1;
  void flush() {
    if (pending >= 0) {
      rows.add([fields[pending]]);
      pending = -1;
    }
  }

  for (var i = 0; i < fields.length; i++) {
    if (used[i]) continue;
    final field = fields[i];
    if (field.label.isEmpty || field.value.length > 14) {
      flush();
      rows.add([field]);
    } else if (pending < 0) {
      pending = i;
    } else {
      rows.add([fields[pending], field]);
      pending = -1;
    }
  }
  flush();
  return rows;
}

// ---- 女優追蹤 ----

/// 一位追蹤中女優：id（starId）、名、頭像、已知作品 slug 集合
/// （新作 diff 基準）、未睇新作 slug 集合、最後檢查時間。
class ActressFollow {
  const ActressFollow({
    required this.id,
    required this.name,
    this.avatar = '',
    this.knownSlugs = const {},
    this.newSlugs = const {},
    this.checkedAtMs = 0,
    this.baselineDone = false,
  });

  final String id;
  final String name;
  final String avatar;
  final Set<String> knownSlugs;
  final Set<String> newSlugs;
  final int checkedAtMs;

  /// 首次基準建好未：未建好之前唔通知新作。
  final bool baselineDone;

  bool get hasNew => newSlugs.isNotEmpty;

  ActressFollow copyWith({
    String? name,
    String? avatar,
    Set<String>? knownSlugs,
    Set<String>? newSlugs,
    int? checkedAtMs,
    bool? baselineDone,
  }) => ActressFollow(
    id: id,
    name: name ?? this.name,
    avatar: avatar ?? this.avatar,
    knownSlugs: knownSlugs ?? this.knownSlugs,
    newSlugs: newSlugs ?? this.newSlugs,
    checkedAtMs: checkedAtMs ?? this.checkedAtMs,
    baselineDone: baselineDone ?? this.baselineDone,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'avatar': avatar,
    'known': knownSlugs.toList(),
    'new': newSlugs.toList(),
    'checkedAtMs': checkedAtMs,
    'baselineDone': baselineDone,
  };

  static ActressFollow? fromJson(Object? value) {
    if (value is! Map) return null;
    final id = (value['id'] as String? ?? '').trim();
    if (id.isEmpty) return null;
    Set<String> slugs(Object? raw) => {
      for (final row in raw as List? ?? const [])
        if (row is String && row.isNotEmpty) row,
    };
    return ActressFollow(
      id: id,
      name: (value['name'] as String? ?? '').trim(),
      avatar: (value['avatar'] as String? ?? '').trim(),
      knownSlugs: slugs(value['known']),
      newSlugs: slugs(value['new']),
      checkedAtMs: (value['checkedAtMs'] as num?)?.toInt() ?? 0,
      baselineDone: value['baselineDone'] == true,
    );
  }
}

/// 新作 diff：[currentSlugs] 係今次查到嘅作品 slug（第一頁）。
/// 首次（未建基準）：全部當已知、唔標新作。之後：唔喺已知
/// 集合嘅 slug 標新作並併入已知；已標新作未睇嘅保留。
ActressFollow applyActressCheck(
  ActressFollow follow,
  Iterable<String> currentSlugs, {
  required int nowMs,
}) {
  final current = currentSlugs.where((slug) => slug.isNotEmpty).toSet();
  if (!follow.baselineDone) {
    return follow.copyWith(
      knownSlugs: {...follow.knownSlugs, ...current},
      checkedAtMs: nowMs,
      baselineDone: true,
    );
  }
  final fresh = current.difference(follow.knownSlugs);
  return follow.copyWith(
    knownSlugs: {...follow.knownSlugs, ...current},
    newSlugs: {...follow.newSlugs, ...fresh},
    checkedAtMs: nowMs,
  );
}

/// 睇過女優詳情：清走未睇新作提示（已知集合保留）。
ActressFollow markActressSeen(ActressFollow follow) =>
    follow.newSlugs.isEmpty ? follow : follow.copyWith(newSlugs: const {});

/// 追蹤清單排序：有新作排前，其餘按名。
List<ActressFollow> sortedActressFollows(List<ActressFollow> follows) {
  final list = [...follows];
  list.sort((a, b) {
    if (a.hasNew != b.hasNew) return a.hasNew ? -1 : 1;
    return a.name.compareTo(b.name);
  });
  return list;
}

int actressNewCount(List<ActressFollow> follows) =>
    follows.where((follow) => follow.hasNew).length;

// ---- 演員名變體（模組詳情點頭像對 JavBus）----

const _variantChars = <String, List<String>>{
  '亜': ['亞', '亚'],
  '亞': ['亜', '亚'],
  '亚': ['亞', '亜'],
  '沢': ['澤', '泽'],
  '澤': ['沢', '泽'],
  '泽': ['澤', '沢'],
  '浜': ['濱', '滨'],
  '濱': ['浜', '滨'],
  '滨': ['濱', '浜'],
  '斉': ['齊', '齐'],
  '齊': ['斉', '齐'],
  '齐': ['齊', '斉'],
  '恵': ['惠'],
  '惠': ['恵'],
  '絵': ['繪', '绘'],
  '繪': ['絵', '绘'],
  '绘': ['繪', '絵'],
  '桜': ['櫻', '樱'],
  '櫻': ['桜', '樱'],
  '樱': ['櫻', '桜'],
  '凛': ['凜'],
  '凜': ['凛'],
  '遥': ['遙'],
  '遙': ['遥'],
  '咲': ['笑'],
  '真': ['眞'],
  '眞': ['真'],
  '緒': ['绪'],
  '绪': ['緒'],
  '綾': ['绫'],
  '绫': ['綾'],
  '鈴': ['铃'],
  '铃': ['鈴'],
  '愛': ['爱'],
  '爱': ['愛'],
  '優': ['优'],
  '优': ['優'],
  '麗': ['丽'],
  '丽': ['麗'],
  '蘭': ['兰'],
  '兰': ['蘭'],
  '華': ['华'],
  '华': ['華'],
  '夢': ['梦'],
  '梦': ['夢'],
  '島': ['岛'],
  '岛': ['島'],
  '崎': ['﨑'],
  '﨑': ['崎'],
  '国': ['國'],
  '國': ['国'],
  '戸': ['戶', '户'],
  '戶': ['戸', '户'],
  '户': ['戸', '戶'],
  '瀬': ['瀨', '濑'],
  '瀨': ['瀬', '濑'],
  '濑': ['瀬', '瀨'],
  '斎': ['齋', '斋'],
  '齋': ['斎', '斋'],
  '斋': ['斎', '齋'],
  '辺': ['邊', '边'],
  '邊': ['辺', '边'],
  '边': ['辺', '邊'],
  '広': ['廣', '广'],
  '廣': ['広', '广'],
  '广': ['広', '廣'],
  '関': ['關', '关'],
  '關': ['関', '关'],
  '关': ['関', '關'],
  '竜': ['龍', '龙'],
  '龍': ['竜', '龙'],
  '龙': ['竜', '龍'],
  '渋': ['澀', '涩'],
  '澀': ['渋', '涩'],
  '涩': ['渋', '澀'],
  '嶋': ['島', '岛'],
  '嵜': ['崎'],
  '鉄': ['鐵', '铁'],
  '鐵': ['鉄', '铁'],
  '铁': ['鉄', '鐵'],
  '塩': ['鹽', '盐'],
  '鹽': ['塩', '盐'],
  '盐': ['塩', '鹽'],
  '芸': ['藝', '艺'],
  '藝': ['芸', '艺'],
  '艺': ['芸', '藝'],
  '顔': ['顏', '颜'],
  '顏': ['顔', '颜'],
  '颜': ['顔', '顏'],
  '顕': ['顯', '显'],
  '顯': ['顕', '显'],
  '显': ['顕', '顯'],
  '亀': ['龜', '龟'],
  '龜': ['亀', '龟'],
  '龟': ['亀', '龜'],
  '円': ['圓', '圆'],
  '圓': ['円', '圆'],
  '圆': ['円', '圓'],
  '万': ['萬'],
  '萬': ['万'],
  '写': ['寫'],
  '寫': ['写'],
  '画': ['畫'],
  '畫': ['画'],
  '会': ['會'],
  '會': ['会'],
  '対': ['對', '对'],
  '對': ['対', '对'],
  '对': ['対', '對'],
  '応': ['應', '应'],
  '應': ['応', '应'],
  '应': ['応', '應'],
  '圧': ['壓', '压'],
  '壓': ['圧', '压'],
  '压': ['圧', '壓'],
  '囲': ['圍', '围'],
  '圍': ['囲', '围'],
  '围': ['囲', '圍'],
  '団': ['團', '团'],
  '團': ['団', '团'],
  '团': ['団', '團'],
  '図': ['圖', '图'],
  '圖': ['図', '图'],
  '图': ['図', '圖'],
  '声': ['聲'],
  '聲': ['声'],
  '旧': ['舊'],
  '舊': ['旧'],
  '楽': ['樂', '乐'],
  '樂': ['楽', '乐'],
  '乐': ['楽', '樂'],
  '歳': ['歲', '岁'],
  '歲': ['歳', '岁'],
  '岁': ['歳', '歲'],
  '気': ['氣', '气'],
  '氣': ['気', '气'],
  '气': ['気', '氣'],
  '浄': ['淨', '净'],
  '淨': ['浄', '净'],
  '净': ['浄', '淨'],
  '満': ['滿', '满'],
  '滿': ['満', '满'],
  '满': ['満', '滿'],
  '湾': ['灣'],
  '灣': ['湾'],
  '営': ['營', '营'],
  '營': ['営', '营'],
  '营': ['営', '營'],
  '争': ['爭'],
  '爭': ['争'],
  '産': ['產', '产'],
  '產': ['産', '产'],
  '产': ['産', '產'],
  '当': ['當'],
  '當': ['当'],
  '発': ['發', '发'],
  '發': ['発', '发'],
  '发': ['発', '發'],
  '礼': ['禮'],
  '禮': ['礼'],
  '稲': ['稻'],
  '稻': ['稲'],
  '穂': ['穗'],
  '穗': ['穂'],
  '糸': ['絲', '丝'],
  '絲': ['糸', '丝'],
  '丝': ['糸', '絲'],
  '経': ['經', '经'],
  '經': ['経', '经'],
  '经': ['経', '經'],
  '総': ['總', '总'],
  '總': ['総', '总'],
  '总': ['総', '總'],
  '続': ['續', '续'],
  '續': ['続', '续'],
  '续': ['続', '續'],
  '脳': ['腦', '脑'],
  '腦': ['脳', '脑'],
  '脑': ['脳', '腦'],
  '荘': ['莊', '庄'],
  '莊': ['荘', '庄'],
  '庄': ['荘', '莊'],
  '処': ['處', '处'],
  '處': ['処', '处'],
  '处': ['処', '處'],
  '号': ['號'],
  '號': ['号'],
  '装': ['裝'],
  '裝': ['装'],
  '観': ['觀', '观'],
  '觀': ['観', '观'],
  '观': ['観', '觀'],
  '触': ['觸'],
  '觸': ['触'],
  '訳': ['譯', '译'],
  '譯': ['訳', '译'],
  '译': ['訳', '譯'],
  '証': ['證', '证'],
  '證': ['証', '证'],
  '证': ['証', '證'],
  '読': ['讀', '读'],
  '讀': ['読', '读'],
  '读': ['読', '讀'],
  '変': ['變', '变'],
  '變': ['変', '变'],
  '变': ['変', '變'],
  '軽': ['輕', '轻'],
  '輕': ['軽', '轻'],
  '轻': ['軽', '輕'],
  '両': ['輛', '两'],
  '輛': ['両', '两'],
  '两': ['両', '輛'],
  '医': ['醫'],
  '醫': ['医'],
  '釈': ['釋', '释'],
  '釋': ['釈', '释'],
  '释': ['釈', '釋'],
  '録': ['錄', '录'],
  '錄': ['録', '录'],
  '录': ['録', '錄'],
  '随': ['隨'],
  '隨': ['随'],
  '険': ['險', '险'],
  '險': ['険', '险'],
  '险': ['険', '險'],
  '隠': ['隱', '隐'],
  '隱': ['隠', '隐'],
  '隐': ['隠', '隱'],
  '雑': ['雜', '杂'],
  '雜': ['雑', '杂'],
  '杂': ['雑', '雜'],
  '静': ['靜'],
  '靜': ['静'],
  '髪': ['髮'],
  '髮': ['髪'],
  '麦': ['麥'],
  '麥': ['麦'],
  '黄': ['黃'],
  '黃': ['黄'],
  '黒': ['黑'],
  '黑': ['黒'],
  '点': ['點'],
  '點': ['点'],
  '齢': ['齡', '龄'],
  '齡': ['齢', '龄'],
  '龄': ['齢', '齡'],
  '頬': ['頰'],
  '頰': ['頬'],
  '駆': ['驅', '驱'],
  '驅': ['駆', '驱'],
  '驱': ['駆', '驅'],
  '売': ['賣', '卖'],
  '賣': ['売', '卖'],
  '卖': ['売', '賣'],
  '頼': ['賴', '赖'],
  '賴': ['頼', '赖'],
  '赖': ['頼', '賴'],
  '賛': ['贊', '赞'],
  '贊': ['賛', '赞'],
  '赞': ['賛', '贊'],
  '獣': ['獸', '兽'],
  '獸': ['獣', '兽'],
  '兽': ['獣', '獸'],
  '盗': ['盜'],
  '盜': ['盗'],
  '館': ['舘'],
  '舘': ['館'],
  '高': ['髙'],
  '髙': ['高'],
  '清': ['淸'],
  '淸': ['清'],
  '涼': ['凉'],
  '凉': ['涼'],
  '笑': ['咲'],
};

/// 演員名搜尋變體（去重、保持次序）：原文、繁體化、簡體化，
/// 再逐字換常見異體字（每次只換一個位置）。
List<String> actressNameVariants(String name) {
  final base = name.trim().replaceAll(RegExp(r'\s+'), '');
  if (base.isEmpty) return const [];
  final seen = <String>{};
  final out = <String>[];
  void add(String value) {
    final text = value.trim();
    if (text.isNotEmpty && seen.add(text)) out.add(text);
  }

  add(name.trim());
  add(base);
  add(zhCanonical(base));
  add(zhSimplified(base));
  final seeds = [...out];
  for (final seed in seeds) {
    for (var i = 0; i < seed.length; i++) {
      final variants = _variantChars[seed[i]];
      if (variants == null) continue;
      for (final variant in variants) {
        add(seed.replaceRange(i, i + 1, variant));
      }
    }
  }
  return out;
}

/// 名字精確配對（去空格、繁簡統一後相同）。
bool actressNameMatches(String candidate, String name) {
  String norm(String text) =>
      zhCanonical(text).replaceAll(RegExp(r'\s+'), '').trim();
  return norm(candidate) == norm(name) && norm(name).isNotEmpty;
}

/// [markActressSeen] 別名（LocalStore 同名方法入面避免遮蔽）。
ActressFollow markActressSeenFollow(ActressFollow follow) =>
    markActressSeen(follow);

/// 模組演員名 → JavBus 女優搜尋候選名（優先序，去空格去重）：
/// MissAV 等模組返中文名（多數係日文漢字名嘅簡體／繁體形，
/// 有時係「中文名（日文名）」格式），JavBus 女優庫係日文名。
/// 順序：括號內日文名 → [extra]（AVDB 別名表／gfriends 檔名／
/// 繁→日漢字形，由呼叫方經 CastAvatarResolver 提供）→
/// 繁體化 → 原文（去括號）→ 簡體化 → 異體字逐字變體。
List<String> actressSearchNames(
  String name, {
  Iterable<String> extra = const [],
}) {
  final raw = name.trim();
  if (raw.isEmpty) return const [];
  final bracket = RegExp(r'[（(]([^）)]*)[）)]').firstMatch(raw);
  final inner = (bracket?.group(1) ?? '').replaceAll(RegExp(r'\s+'), '');
  final base = raw
      .replaceAll(RegExp(r'[（(][^）)]*[）)]'), '')
      .replaceAll(RegExp(r'\s+'), '');
  final seen = <String>{};
  final out = <String>[];
  void add(String value) {
    final text = value.trim().replaceAll(RegExp(r'\s+'), '');
    if (text.isNotEmpty && seen.add(text)) out.add(text);
  }

  add(inner);
  for (final value in extra) {
    add(value);
  }
  add(zhCanonical(base));
  add(base);
  add(zhSimplified(base));
  // 異體字逐字變體（日文新字體／繁／簡互換），種子用上面
  // 已經排好嘅候選，唔好用帶括號原文。
  final seeds = [...out];
  for (final seed in seeds) {
    for (var i = 0; i < seed.length; i++) {
      final variants = _variantChars[seed[i]];
      if (variants == null) continue;
      for (final variant in variants) {
        add(seed.replaceRange(i, i + 1, variant));
      }
    }
  }
  return out;
}

/// JavBus 女優名係咪同候選名精確對上：去空格逐字相同，或者
/// 繁簡統一後相同（彩月七緒 ≡ 彩月七绪）。唔做模糊配對，
/// 搜尋結果入面嘅近似名唔算。
bool actressTitleMatches(String title, Iterable<String> candidates) {
  final text = title.trim().replaceAll(RegExp(r'\s+'), '');
  if (text.isEmpty) return false;
  for (final candidate in candidates) {
    if (text == candidate.replaceAll(RegExp(r'\s+'), '')) return true;
    if (actressNameMatches(text, candidate)) return true;
  }
  return false;
}

/// searchstar 結果入面精確對上候選名嘅女優（按 id 去重）。
/// 呼叫方規則：啱啱 1 個先跳女優頁；0 個試下一個候選名；
/// 多過 1 個（同名多人）唔跳，跌返舊行為。
List<Drama> javbusActressMatches(
  Iterable<Drama> items,
  Iterable<String> candidates,
) {
  final byId = <String, Drama>{};
  for (final item in items) {
    if (!actressTitleMatches(item.title, candidates)) continue;
    final id = item.sourceId.startsWith('actress:')
        ? item.sourceId.substring('actress:'.length)
        : item.id;
    if (id.isNotEmpty) byId[id] = item;
  }
  return byId.values.toList();
}

/// 追劇頁女優格搜尋過濾：名包含關鍵字（繁簡統一後比對，
/// 日文名照原文包含）。空關鍵字全部顯示。
bool actressFollowMatches(String name, String query) {
  final text = query.trim().replaceAll(RegExp(r'\s+'), '');
  if (text.isEmpty) return true;
  final target = name.replaceAll(RegExp(r'\s+'), '');
  return target.contains(text) ||
      zhCanonical(target).contains(zhCanonical(text)) ||
      zhSimplified(target).contains(zhSimplified(text));
}

/// 日本AV搜尋預設 tab：0 番號、1 女優。純英數／dash（番號或
/// 前綴，例 abw-001、ABW）去番號；含漢字／假名（女優名）去女優。
int javbusSearchTabFor(String query) {
  final text = query.trim();
  if (text.isEmpty) return 0;
  return RegExp(r'^[A-Za-z0-9\-_ ]+$').hasMatch(text) ? 0 : 1;
}

/// 詳情診斷顯示（fix18）：核心 detail() 回傳分類 token
/// （source/page/trailer/tile/box/cookies/expired/ua/cache/
/// fail/stills），呢度解析成人話逐行顯示，俾用戶截圖睇
/// 邊一步斷（保存探測放行但詳情冇預告片嗰陣：係頁面匿名
/// 版、跌咗後備來源、定係登入版但抽唔到直鏈）。文案書面
/// 語、經 zh() 繁簡跟轉；只顯示分類同數目，唔顯示 Cookie
/// 內容／帳號資料／直鏈地址。token 空或者認唔到回空清單，
/// 詳情頁唔顯示診斷區。
List<String> javbusDiagnosticLines(String diagnostic) {
  final fields = <String, String>{};
  for (final pair in diagnostic.split(';')) {
    final at = pair.indexOf('=');
    if (at <= 0) continue;
    fields[pair.substring(0, at).trim()] = pair.substring(at + 1).trim();
  }
  if (fields.isEmpty) return const [];
  final page = switch (fields['page']) {
    'authed' => '登录版',
    'anon' => '匿名版（未登录状态）',
    'fallback' => '后备来源页面',
    'public' => '公开页面（免登录）',
    _ => '未能确认',
  };
  final trailer = switch (fields['trailer']) {
    'page' => '已取得（页面内嵌）',
    'official' => '已取得（官网后备）',
    'endpoint' => '已取得（站方接口）',
    'javtrailers' => '已取得（JavTrailers 镜像）',
    'mgs' => '已取得（MGS 官网样片）',
    _ => '未取得',
  };
  final media = switch (fields['media']) {
    'avbase' => 'avbase 官网无水印图',
    'fallback' => '后备图（avbase 未命中）',
    'pending' => 'avbase 官网图载入中',
    _ => '',
  };
  final tile = switch (fields['tile']) {
    'authed' => '登录版预告片格',
    'anon' => '匿名版预告片格（指向登录）',
    'preview' => '只有预告片标记',
    _ => '没有预告片格',
  };
  final fail = switch (fields['fail']) {
    'loginwall' => 'JavDB 登录限制',
    'geoblock' => 'JavDB 出口受地区限制',
    'ratelimit' => 'JavDB 请求限流',
    'network' => 'JavDB 网络失败',
    _ => '',
  };
  final api = switch (fields['api']) {
    'ok' => '自家 API 已取得',
    'geo' => '自家 API 出口受地区限制',
    'geo-direct-trailer' => '自家 API 出口受地区限制，预告片由直连补上',
    'ok-direct-trailer' => '自家 API 已取得，预告片由直连补上',
    // fix20 搬机：中間層搬去第二部機經鏡像代攞，詳情
    // 自家 API 優先，唔通先跌直連；診斷分明邊條通道。
    'direct' => '直连（自家 API 未取得）',
    'geo-direct' => '自家 API 出口受地区限制，预告片由直连补上',
    'ok-direct' => '自家 API 已取得，预告片由直连补上',
    _ => '',
  };
  // fix20：保存时探測結果（已確認登入版／未能確認／舊保存
  // 未記錄），同逐域名直連嘗試分類，截圖一眼分到斷點係
  // 保存未確認、邊個域名回匿名版／登入牆／限流，定係
  // 登入版但抽唔到直鏈。只顯示分類，唔顯示 Cookie 內容。
  final probe = switch (fields['probe']) {
    'authed' => '保存时已确认登录版',
    'unknown' => '保存时未能确认登录状态',
    _ => '',
  };
  String attemptLabel(String entry) {
    final match = RegExp(r'^(.+?\.com|cooldown)-(.+)$').firstMatch(entry);
    if (match == null) return entry;
    final host = match.group(1)!;
    final kind = match.group(2)!;
    final label = switch (kind) {
      'authed' => '登录版',
      'anon' => '匿名版',
      'unknown' => '未能确认',
      'anonpage' => '匿名版（Cookie 未生效）',
      'loginwall' => '登录墙',
      'loginwall403' => '登录墙/封锁（403）',
      'geoblock451' => '地区封锁（451）',
      'ratelimit' => '限流',
      'network' => '网络错误',
      'missing' => '找不到（404）',
      _ when kind.startsWith('ratelimit') => '限流（${kind.substring(9)}）',
      _ when kind.startsWith('cache-') =>
        '缓存（${attemptLabel('x.com-${kind.substring(6)}').split('：').last}）',
      _ => kind,
    };
    return host == 'cooldown' ? '冷却中未请求：$label' : '$host：$label';
  }

  final attemptsRaw = fields['attempts'] ?? '';
  final attempts = attemptsRaw.isEmpty || attemptsRaw == 'none'
      ? ''
      : attemptsRaw.split('/').map(attemptLabel).join('；');
  final cookies = fields['cookies'] ?? '0';
  final expired = fields['expired'] == '1';
  return [
    zh('诊断信息（截图反馈时请包含这一区）'),
    zh('详情来源：${fields['source'] ?? '未知'}'),
    zh('页面状态：$page'),
    zh('预告片直链：$trailer'),
    zh('预告片格：$tile'),
    zh('预告片容器：${fields['box'] == '1' ? '有' : '没有'}'),
    zh('已保存 Cookie：$cookies 个${expired ? '（已标记过期）' : ''}'),
    zh('浏览器 UA：${fields['ua'] == '1' ? '已保存' : '未保存'}'),
    if (media.isNotEmpty) zh('封面剧照：$media'),
    zh('详情缓存：${fields['cache'] == '1' ? '命中缓存' : '实时取得'}'),
    if (api.isNotEmpty) zh('数据通道：$api'),
    if (probe.isNotEmpty) zh('保存探测：$probe'),
    if (attempts.isNotEmpty) zh('JavDB 请求尝试：$attempts'),
    if (fail.isNotEmpty) zh('JavDB 失败原因：$fail'),
    zh('剧照：${fields['stills'] ?? '0'} 张'),
  ];
}

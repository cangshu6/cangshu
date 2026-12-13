import '../../source_modules.dart';

/// 模組分組（同探索頁來源選擇器一致）：小說優先，其次圖片，
/// 其次漫畫，其次短劇，其次限制級，其餘正常影視。回傳
/// 0/1/2/3/4/5 對應 [moduleGroupTitles] 次序。adult 仍控制
/// 權益把關，只係分組唔入限制級組。
int moduleGroupOf({
  required bool adult,
  required bool comic,
  required bool image,
  required bool novel,
  required bool shortDrama,
}) => novel
    ? 4
    : image
    ? 3
    : comic
    ? 2
    : shortDrama
    ? 5
    : adult
    ? 1
    : 0;

const moduleGroupTitles = ['正常影视', '限制级', '漫画', '图片', '小说', '短剧'];

int moduleEntryGroup(ModuleIndexEntry entry) => moduleGroupOf(
  adult: entry.adult,
  comic: entry.comic,
  image: entry.image,
  novel: entry.novel,
  shortDrama: entry.shortDrama,
);

/// 每組模組數目（跟 [moduleGroupTitles] 次序）。在線倉庫分類
/// chips 用未安裝清單計，唔隨搜尋關鍵字跳動。
List<int> catalogGroupCounts(List<ModuleIndexEntry> entries) {
  final counts = List<int>.filled(moduleGroupTitles.length, 0);
  for (final entry in entries) {
    counts[moduleEntryGroup(entry)]++;
  }
  return counts;
}

/// 在線倉庫可見清單：分類 chips 同搜尋關鍵字一齊過濾（AND）。
/// [group] 為 null 即全部；關鍵字比對名稱或標識（唔分大小寫）。
List<ModuleIndexEntry> filterCatalogEntries(
  List<ModuleIndexEntry> entries, {
  required int? group,
  required String query,
}) {
  final keyword = query.trim().toLowerCase();
  return [
    for (final entry in entries)
      if ((group == null || moduleEntryGroup(entry) == group) &&
          (keyword.isEmpty ||
              entry.name.toLowerCase().contains(keyword) ||
              entry.id.toLowerCase().contains(keyword)))
        entry,
  ];
}

/// 綠色模式（成人內容關閉）商店過濾：adult 模組一律唔顯示，
/// 不論分組——成人小說／漫畫分組唔入限制級組，照隱藏。
bool greenModeHides({required bool showAdultContent, required bool adult}) =>
    !showAdultContent && adult;

/// 商店索引清單套綠色模式：在線倉庫同內置 tab 共用，分類
/// chips 數目同「安裝全部」跟過濾後清單，口徑一致。
List<ModuleIndexEntry> visibleCatalogEntries(
  List<ModuleIndexEntry> entries, {
  required bool showAdultContent,
}) => [
  for (final entry in entries)
    if (!greenModeHides(showAdultContent: showAdultContent, adult: entry.adult))
      entry,
];

/// 已安裝清單套綠色模式：「更新全部」跟過濾後清單計，
/// 隱藏嘅成人模組唔更新，同「安裝全部」行為一致。
List<SourceModule> visibleInstalledModules(
  List<SourceModule> modules, {
  required bool showAdultContent,
}) => [
  for (final module in modules)
    if (!greenModeHides(
      showAdultContent: showAdultContent,
      adult: module.adult,
    ))
      module,
];

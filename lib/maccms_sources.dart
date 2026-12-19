import 'local_store.dart';
import 'models.dart';

/// MacCMS 通用源（影視庫）：伺服器管理嘅站源，唔係模組。核心按
/// 伺服器清單（GET /maccms/sources）動態註冊，Dart 側清單存喺
/// [LocalStore.macCmsServerSources] 快取；未攞過清單時用內置預設
/// 五源（同核心預設一致，id 同舊內置模組時期相同，追劇/歷史
/// 記錄照常對應）。
// 仓鼠：内置/服务器 MacCMS 源全部清除，无默认源。
const macCmsDefaultSourceIds = <String>[];

/// [LocalStore] 入面影視庫分頁自己嘅站源選擇鍵（同探索頁嘅
/// 全域 `source` 分開，兩個分頁互不干擾）。
const macCmsScopeKey = 'maccms';

/// 現行 MacCMS 站源 id 清單：伺服器快取同核心已註冊嘅 MacCMS
/// 源取聯集（快取過時/部分、同步傳播舊清單都唔會令已註冊嘅源
/// 消失；伺服器刪源時核心會註銷，聯集自動跟住收窄）。兩邊都冇
/// 先用內置預設。
List<String> macCmsSourceIds(LocalStore store) => const [];

/// 呢個站源係咪 MacCMS 通用源（贊助播放閘門用）。
bool isMacCmsSource(LocalStore store, String sourceId) =>
    macCmsSourceIds(store).contains(sourceId);

/// 限制級 MacCMS 站源 id（伺服器清單 adult=true，或核心註冊表
/// 標咗 adult 嘅 MacCMS 源）：影視庫選擇器分「限制級」組、
/// 綠色模式成源隱藏用。
Set<String> macCmsAdultSourceIds(LocalStore store) => {
  for (final source in store.macCmsServerSources)
    if (source['adult'] == true) source['id'] as String? ?? '',
  for (final site in SourceSite.values)
    if (site.macCms && site.adult) site.id,
}..remove('');

/// 影視庫分頁實際可用嘅 MacCMS 站源 id：綠色模式（顯示成人
/// 內容關閉）剔走限制級源，當前揀咗嘅源係限制級時 scopedSource
/// 會自動退回第一個正常源。閘門/同步用嘅 [macCmsSourceIds]
/// 維持全清單，唔受綠色模式影響。
List<String> macCmsVisibleSourceIds(LocalStore store) {
  final ids = macCmsSourceIds(store);
  if (store.showAdultContent) return ids;
  final adult = macCmsAdultSourceIds(store);
  return [
    for (final id in ids)
      if (!adult.contains(id)) id,
  ];
}

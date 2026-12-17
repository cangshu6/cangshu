import 'catalog_sort.dart';
import 'models.dart';

List<SourceSite> followedSources(List<Drama> dramas) => [
  for (final site in SourceSite.values)
    if (dramas.any((drama) => drama.source == site.id)) site,
];

bool matchesFollowTitle(Drama drama, String query) =>
    matchesTitle(drama.title, query);

/// 追劇頁 TMDB 卡 caption：跟 TMDB tab 卡一樣出分類／評分，
/// 唔好用追劇「未观看 · 共 X 集」（TMDB 收藏冇集數／觀看
/// 進度，episodes 係 0，寫未观看係假資訊）。
String tmdbFollowCaption(Drama drama) => [
  if (drama.category.isNotEmpty) drama.category,
  if (drama.score.isNotEmpty) '★ ${drama.score}',
].join(' · ');

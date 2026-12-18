import 'dart:async';

import 'package:flutter/foundation.dart';

import 'core_bridge.dart';
import 'follow_state.dart';
import 'local_store.dart';
import 'models.dart';

const episodeGroupSize = 30;

class DramaDetails extends ChangeNotifier {
  DramaDetails(this.repository, this.store, Drama drama)
    : _drama = repository.catalogUpdates.current(drama),
      _epoch = store.profileEpoch {
    store.addListener(_notify);
    load();
  }
  final AppRepository repository;
  final LocalStore store;
  final int _epoch;
  Drama _drama;
  List<Episode> _episodes = const [];
  List<DramaSeason> _seasons = const [];
  List<CastMember> _cast = const [];
  String _warning = '';
  String? _error;
  bool _loading = false;
  bool _seasonsLoading = false;
  String _seasonsFor = '';
  int _group = 0;
  int _generation = 0;
  bool _disposed = false;

  Drama get drama => _drama;
  List<Episode> get episodes => _episodes;
  List<DramaSeason> get seasons => _seasons;
  List<CastMember> get cast => _cast;
  String get warning => _warning;
  String? get error => _error;
  bool get loading => _loading;
  bool get allowed =>
      store.profileEpoch == _epoch && store.allowsSource(_drama.source);
  WatchEntry? get watch => allowed ? store.watched(_drama.id) : null;
  int get resumeIndex => resumeEpisodeIndex(_episodes, watch);
  int? get currentIndex {
    final number = watch?.episode;
    final index = _episodes.indexWhere((episode) => episode.number == number);
    return index < 0 ? null : index;
  }

  int get groupCount => (_episodes.length / episodeGroupSize).ceil();
  int get group => _group;
  List<Episode> get groupEpisodes => episodesIn(_group);

  List<Episode> episodesIn(int group) =>
      _episodes.skip(group * episodeGroupSize).take(episodeGroupSize).toList();

  String groupLabel(int group) {
    final start = group * episodeGroupSize;
    final end = (start + episodeGroupSize).clamp(0, _episodes.length) - 1;
    return '${_episodes[start].number}-${_episodes[end].number}';
  }

  void selectGroup(int group) {
    if (group == _group || group < 0 || group >= groupCount) return;
    _group = group;
    _notify();
  }

  Future<void> load() async {
    if (!allowed) return;
    final generation = ++_generation;
    _loading = true;
    _error = null;
    _notify();
    if (_seasonsFor != _drama.id) {
      unawaited(_loadSeasons(generation));
    }
    // ensureVerified 唔阻塞首屏：詳情直接攞，唔好入頁先等驗證
    // 探測（過期驗證要靜默開頁探，慢嗰陣成個首屏一齊等）。
    // detail 失敗先補驗一次再重試——要驗證／要恢復橋接登記嘅源
    // 第一次會失敗，補驗（互動挑戰即時彈驗證頁，撳完自動儲存）
    // 之後重試就通；detail 成功就唔驗，唔喺用戶睇緊詳情嗰陣
    // 背景彈驗證頁出嚟。目錄入口（SourceCatalog）照舊先驗。
    try {
      final detail = await repository.detail(_drama);
      if (!_current(generation)) return;
      _applyDetail(detail, generation);
    } catch (_) {
      if (!_current(generation)) return;
      try {
        await repository.ensureVerified(_drama.source);
        if (!_current(generation)) return;
        final detail = await repository.detail(_drama);
        if (!_current(generation)) return;
        _applyDetail(detail, generation);
      } catch (error) {
        if (!_current(generation)) return;
        _error = error.toString();
        _loading = false;
        _notify();
        repository.catalogUpdates.publish(_drama, retryCover: true);
      }
    }
  }

  void _applyDetail(DramaDetail detail, int generation) {
    // 季數喺補驗之前攞可能失敗咗（橋接未恢復）：詳情成功後
    // 季數仲未有就再攞一次，唔好成頁冇季數條。
    if (!_seasonsLoading && _seasonsFor != _drama.id) {
      unawaited(_loadSeasons(generation));
    }
    _drama = repository.catalogUpdates.current(_drama).merge(detail.drama);
    _episodes = detail.episodes;
    _cast = detail.cast;
    _warning = detail.warning;
    _group = groupCount == 0 ? 0 : resumeIndex ~/ episodeGroupSize;
    _loading = false;
    _notify();
    repository.catalogUpdates.publish(_drama, retryCover: true);
    unawaited(store.refreshDrama(_drama).catchError((Object _) {}));
    unawaited(_supplement(generation));
  }

  Future<void> _loadSeasons(int generation) async {
    if (_seasonsLoading) return;
    _seasonsLoading = true;
    final dramaId = _drama.id;
    try {
      final seasons = await repository.seasons(_drama);
      if (!_current(generation)) return;
      _seasons = seasons;
      _seasonsFor = dramaId;
      _notify();
    } catch (_) {
    } finally {
      _seasonsLoading = false;
    }
  }

  Future<void> selectSeason(DramaSeason season) async {
    if (!allowed || season.drama.id == _drama.id) return;
    _drama = repository.catalogUpdates.current(season.drama);
    if (_seasons.any((entry) => entry.drama.id == _drama.id)) {
      _seasonsFor = _drama.id;
    }
    _episodes = const [];
    _cast = const [];
    _warning = '';
    _group = 0;
    _notify();
    await load();
  }

  /// 補充資料（順序，唔好同 detail 並行）：模組嘅 needsExtraMetadata
  /// 憑 detail 先有嘅欄位判斷使唔使補（例如 7mmtv 睇 tags／onlineDate、
  /// 69shuba 睇 intro），用詳情前嘅 drama 並行跑會令佢哋誤判、重複
  /// 拉多次 detail。所以 supplement 一定等 detail 完成先用新 _drama 跑。
  Future<void> _supplement(int generation) async {
    try {
      final fresh = await repository.supplementMetadata(_drama);
      if (fresh == null || !_current(generation)) return;
      _drama = _drama.merge(fresh);
      _notify();
      repository.catalogUpdates.publish(_drama);
      await store.refreshDrama(_drama);
    } catch (_) {}
  }

  bool _current(int generation) =>
      !_disposed && generation == _generation && allowed;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    store.removeListener(_notify);
    super.dispose();
  }
}

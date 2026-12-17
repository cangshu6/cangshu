import 'dart:async';

import 'package:flutter/foundation.dart';

import 'core_bridge.dart';
import 'models.dart';
import 'zh_script.dart';

class PlaybackPreloader extends ChangeNotifier {
  PlaybackPreloader(this.repository, {DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final AppRepository repository;
  final DateTime Function() _now;
  PlaybackPlan? _ready;
  String? _identity;
  Timer? _delay;
  DateTime _expires = DateTime(2000), _retryAt = DateTime(2000);
  int _generation = 0;
  bool _closed = false, loading = false;
  String error = '';
  void _release(PlaybackPlan plan) =>
      unawaited(repository.release(plan.session).catchError((Object _) {}));

  bool get ready => _ready != null && _now().isBefore(_expires);

  String get status {
    if (_ready != null && _now().isBefore(_expires)) {
      final bytes = _ready!.prefetchedBytes;
      return _ready!.local
          ? zh('下一集已下载')
          : bytes > 0
          ? zh('下一集已准备 · 预取 ${(bytes / 1024).ceil()} KB')
          : zh('下一集播放地址已准备');
    }
    if (loading || _delay != null) return zh('正在准备下一集');
    return error.isNotEmpty ? zh('下一集预加载暂不可用，切集时会重新获取') : zh('播放后段提前准备下一集');
  }

  String _key(
    Drama drama,
    Episode episode,
    int quality,
    bool online,
    bool adBlock,
  ) =>
      '${drama.id}\u0000${episode.number}\u0000$quality\u0000$online\u0000$adBlock';

  void prepare(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
    bool adBlock = true,
  }) {
    if (_closed) return;
    final identity = _key(drama, episode, quality, online, adBlock);
    if (_identity != identity) {
      clear();
      _identity = identity;
    }
    if (_ready != null && !_now().isBefore(_expires)) {
      final expired = _ready!;
      _ready = null;
      _release(expired);
    }
    if (_ready != null ||
        loading ||
        _delay != null ||
        _now().isBefore(_retryAt)) {
      return;
    }
    final ticket = _generation;
    _delay = Timer(const Duration(milliseconds: 600), () async {
      _delay = null;
      loading = true;
      notifyListeners();
      try {
        // 播放憑證過期／就快過期（3 分鐘容差內）：自動重新
        // 解析一次，唔直接報錯。第二次仲係過期先至放棄，
        // 切集嗰陣會再攞。
        for (var attempt = 0; ; attempt++) {
          final plan = await repository.preload(
            drama,
            episode,
            quality: quality,
            online: online,
            adBlock: adBlock,
          );
          if (_closed || ticket != _generation) {
            if (plan != null) await repository.release(plan.session);
            return;
          }
          if (plan == null || plan.url.isEmpty) {
            throw AppFailure(zh('未取得预加载结果'));
          }
          var expires = _now().add(const Duration(minutes: 8));
          DateTime? authorizationExpiry;
          if (plan.expiresAt > 0) {
            authorizationExpiry = DateTime.fromMillisecondsSinceEpoch(
              plan.expiresAt,
            ).subtract(const Duration(seconds: 30));
            if (authorizationExpiry.isBefore(expires)) {
              expires = authorizationExpiry;
            }
          }
          final credentialStale =
              authorizationExpiry != null &&
              !authorizationExpiry.isAfter(
                _now().add(const Duration(minutes: 3)),
              );
          if (credentialStale && attempt == 0) {
            _release(plan);
            continue;
          }
          // 第二次解析返嚟仍然喺容差內就快過期：唔好照收，
          // 唔係切集嗰陣好可能已經過期；放棄預載，切集再攞。
          if (credentialStale) {
            _release(plan);
            throw AppFailure(zh('下一集播放凭证即将过期'));
          }
          if (!expires.isAfter(_now())) {
            _release(plan);
            throw AppFailure(zh('下一集播放凭证即将过期'));
          }
          _ready = plan;
          _expires = expires;
          error = '';
          break;
        }
      } catch (failure) {
        if (_closed || ticket != _generation) return;
        error = failure.toString();
        _retryAt = _now().add(const Duration(seconds: 30));
      } finally {
        if (!_closed && ticket == _generation) {
          loading = false;
          notifyListeners();
        }
      }
    });
    notifyListeners();
  }

  PlaybackPlan? take(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
    bool adBlock = true,
  }) {
    final result =
        _identity == _key(drama, episode, quality, online, adBlock) &&
            _now().isBefore(_expires)
        ? _ready
        : null;
    if (result != null) _ready = null;
    clear();
    return result;
  }

  void pause() {
    final changed = loading || _delay != null;
    _generation++;
    _delay?.cancel();
    _delay = null;
    if (loading) {
      unawaited(repository.cancelPreload().catchError((Object _) {}));
    }
    loading = false;
    if (changed && !_closed) notifyListeners();
  }

  void clear() {
    pause();
    final old = _ready;
    _ready = null;
    _identity = null;
    _retryAt = DateTime(2000);
    error = '';
    if (old != null) _release(old);
    if (!_closed) notifyListeners();
  }

  @override
  void dispose() {
    _closed = true;
    clear();
    super.dispose();
  }
}

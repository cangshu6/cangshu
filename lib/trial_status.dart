/// 試用期解析層（唯一入口）：所有試用欄位解析集中喺呢度，唔好
/// 喺 UI / 引擎 / 閘門各自散寫。伺服器定咗正式欄位名之後，
/// 只需改呢個檔案（加/減接受的 key 同值格式），其餘代碼唔使郁。
///
/// 伺服器契約（假設，以伺服器實作為準）：帳號狀態 API（現行
/// GET /entitlements，回傳 {adult: bool}）附帶試用資訊。
/// 接受的欄位（頂層優先於巢狀 trial map 內的同名欄位）：
///   試用到期時間：trial_until / trialUntil / trial_end / trialEnd /
///     trial_expires_at / trialExpiresAt（巢狀 trial map 內亦接受 until）
///     值：ISO 8601 字串、epoch 毫秒（num 或數字字串，>= 1e12）、
///     epoch 秒（num 或數字字串，< 1e12）。
///   剩餘日數：trial_days_left / trialDaysLeft / days_left / daysLeft
///     值：num 或數字字串（有明確日數時以佢為準，唔用到期時間重計）。
///   已到期：trial_expired / trialExpired（bool，或 'true'/'false'）。
///   巢狀：trial: {until / days_left / expired, ...}。
/// 到期後 entitlements 的 adult 應為 false（伺服器負責）；app 側
/// 只用 trial 資料做顯示同提示，唔用佢改閘門判斷（下載仍以
/// adult 快取 + 伺服器 403 為準）。
///
/// 日數語義：剩餘日數向上取整（最後不足一日都計 1 日），
/// 到期一刻（trialUntil <= now）計 0 日、已到期。

const _dayMs = 24 * 60 * 60 * 1000;

const _untilKeys = [
  'trial_until',
  'trialUntil',
  'trial_end',
  'trialEnd',
  'trial_expires_at',
  'trialExpiresAt',
  'until',
];

const _daysLeftKeys = [
  'trial_days_left',
  'trialDaysLeft',
  'days_left',
  'daysLeft',
];

const _expiredKeys = ['trial_expired', 'trialExpired', 'expired'];

class TrialStatus {
  const TrialStatus({
    required this.hasTrial,
    required this.expired,
    required this.daysLeft,
    required this.trialUntil,
    required this.untilIsExact,
  });

  /// 伺服器有冇俾過任何試用資訊（到期時間 / 日數 / 已到期旗標 /
  /// trial map 任一）。冇即係舊伺服器或非試用帳號，唔顯示試用。
  final bool hasTrial;

  /// 試用已到期（明確旗標、到期時間已過，或剩餘日數為 0）。
  final bool expired;

  /// 剩餘日數（向上取整；最後一日計 1）。null 即係唔知有幾多日
  /// （例如伺服器只俾咗 trial: true），顯示唔到日數。
  final int? daysLeft;

  /// 試用到期時間。由到期時間 key 解析出嚟嘅係真值；只有日數 /
  /// 只有「已到期」時係推算值（見 [untilIsExact]），只用嚟存
  /// 快取同提示去重，唔好當準確到期時間顯示。
  final DateTime? trialUntil;

  /// [trialUntil] 係咪由到期時間 key 直接解析（true），
  /// 定係由日數 /「已到期」推算出嚟（false）。
  final bool untilIsExact;

  /// 試用期內（有試用、未到期、知剩幾多日）。帳號頁試用行
  /// 只喺呢個狀態顯示；到期後唔顯示。
  bool get active => hasTrial && !expired && (daysLeft ?? 0) > 0;

  /// 存入 SyncState 嘅 canonical 值（epoch 毫秒；0 = 冇試用資訊）。
  int get trialUntilMs => trialUntil?.millisecondsSinceEpoch ?? 0;

  /// 由帳號狀態 API 回應解析（例如 GET /entitlements 嘅 JSON）。
  factory TrialStatus.fromEntitlements(
    Map<String, dynamic> json, {
    DateTime? now,
  }) {
    final current = now ?? DateTime.now();
    final nested = json['trial'] is Map
        ? Map<String, dynamic>.from(json['trial'] as Map)
        : null;

    Object? pick(List<String> keys) {
      for (final key in keys) {
        final value = json[key];
        if (value != null) return value;
      }
      if (nested != null) {
        for (final key in keys) {
          final value = nested[key];
          if (value != null) return value;
        }
      }
      return null;
    }

    final untilRaw = pick(_untilKeys);
    final daysRaw = pick(_daysLeftKeys);
    final expiredRaw = pick(_expiredKeys);
    final hasTrial =
        untilRaw != null ||
        daysRaw != null ||
        expiredRaw != null ||
        nested != null ||
        json['trial'] == true;
    if (!hasTrial) {
      return const TrialStatus(
        hasTrial: false,
        expired: false,
        daysLeft: null,
        trialUntil: null,
        untilIsExact: false,
      );
    }

    final until = _parseUntil(untilRaw);
    final explicitDays = _parseDays(daysRaw);
    final explicitExpired = _parseExpired(expiredRaw);

    var daysLeft = explicitDays;
    if (daysLeft != null && daysLeft < 0) daysLeft = 0;
    DateTime? effectiveUntil = until;
    var untilIsExact = until != null;
    if (explicitDays != null) {
      if (until == null) {
        // 只有日數：換算做到期時間存快取（近似值；伺服器最好
        // 直接俾 trial_until，咁先準）。
        effectiveUntil = explicitDays > 0
            ? current.add(Duration(days: explicitDays))
            : current;
      }
    } else if (until != null) {
      final remainingMs = until.difference(current).inMilliseconds;
      daysLeft = remainingMs <= 0 ? 0 : ((remainingMs + _dayMs - 1) ~/ _dayMs);
    } else if (explicitExpired) {
      // 已到期但冇到期時間：用而家做快照，俾到期提示去重用。
      effectiveUntil = current;
    }

    final expired =
        explicitExpired ||
        (until != null && !until.isAfter(current)) ||
        (daysLeft != null && daysLeft <= 0);
    return TrialStatus(
      hasTrial: true,
      expired: expired,
      daysLeft: daysLeft,
      trialUntil: effectiveUntil,
      untilIsExact: untilIsExact,
    );
  }

  /// 由 SyncState 快取嘅 trialUntilMs 還原（0 = 冇試用資訊）。
  factory TrialStatus.fromStored(int trialUntilMs, {DateTime? now}) {
    if (trialUntilMs <= 0) {
      return const TrialStatus(
        hasTrial: false,
        expired: false,
        daysLeft: null,
        trialUntil: null,
        untilIsExact: false,
      );
    }
    final current = now ?? DateTime.now();
    final until = DateTime.fromMillisecondsSinceEpoch(trialUntilMs);
    final remainingMs = until.difference(current).inMilliseconds;
    final daysLeft = remainingMs <= 0
        ? 0
        : ((remainingMs + _dayMs - 1) ~/ _dayMs);
    return TrialStatus(
      hasTrial: true,
      expired: remainingMs <= 0,
      daysLeft: daysLeft,
      trialUntil: until,
      untilIsExact: true,
    );
  }
}

DateTime? _parseUntil(Object? value) {
  if (value is num) return _fromEpoch(value);
  if (value is String) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return null;
    final numeric = num.tryParse(trimmed);
    if (numeric != null) return _fromEpoch(numeric);
    return DateTime.tryParse(trimmed);
  }
  return null;
}

/// epoch 數值：>= 1e12 當毫秒，否則當秒。
DateTime? _fromEpoch(num value) {
  if (!value.isFinite) return null;
  final ms = value >= 1000000000000 ? value.toInt() : (value * 1000).toInt();
  // 2100 年後當壞資料：DateTime 超範圍會 throw，唔好俾一個
  // 壞 trial 欄位整冧成個 entitlements 刷新。
  if (ms <= 0 || ms > 4102444800000) return null;
  return DateTime.fromMillisecondsSinceEpoch(ms);
}

int? _parseDays(Object? value) {
  final days = switch (value) {
    final num v when v.isFinite => v.toDouble(),
    final String v => double.tryParse(v.trim()),
    _ => null,
  };
  if (days == null) return null;
  // 不足一日都計 1 日（同到期時間向上取整一致）：0.5 日
  // 唔可以截斷做 0 日當已到期。
  return days <= 0 ? days.toInt() : days.ceil();
}

bool _parseExpired(Object? value) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) return value.trim().toLowerCase() == 'true';
  return false;
}

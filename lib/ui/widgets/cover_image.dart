import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';

import '../../core_bridge.dart';

import '../../cover_loader.dart';
import '../../models.dart';
import '../../zh_script.dart';
import '../app_scope.dart';
import '../cover_blur.dart';
import 'motion/motion_widgets.dart';

const vipGold = Color(0xFFF6C86B);

/// 詳情頁橫幅封面：闊屏封頂置中，唔好成版闊拉到幾百 px 高；
/// 窄屏（可用闊度細過上限）逐 pixel 跟原來一樣全闊。
/// 日本AV 封面（800/536）同 TMDB backdrop（16/9）共用。
class CappedAspectCover extends StatelessWidget {
  const CappedAspectCover({
    super.key,
    required this.aspectRatio,
    required this.child,
    this.maxWidth = 640,
    this.coverKey,
  });

  final double aspectRatio;
  final Widget child;
  final double maxWidth;

  /// 落喺封面盒本身（唔係外層 Center）嘅 key，俾尺寸斷言量
  /// 真封面闊高同置中位置。
  final Key? coverKey;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      key: coverKey,
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: AspectRatio(aspectRatio: aspectRatio, child: child),
    ),
  );
}
const onVipGold = Color(0xFF40300D);

// 封面裁切方向由模組在 manifest 的 coverAlign 申報（"right"/"left"），
// 經站源註冊表查回；未申報時置中裁切。
Alignment _coverAlignment(String source) {
  switch (SourceSite.byId(source).coverAlign) {
    case 'right':
      return Alignment.centerRight;
    case 'left':
      return Alignment.centerLeft;
    default:
      return Alignment.center;
  }
}

/// 模組申報的版本標籤（例如中文字幕、無碼流出）：封面左上角小 pill，
/// 最多顯示 2 個，文字跟用戶繁簡設定轉換。內容完全由模組決定，
/// app 不寫死任何關鍵字。
class VersionBadges extends StatelessWidget {
  const VersionBadges({super.key, required this.badges});
  final List<String> badges;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final badge in badges.take(2))
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: const Color(0xB3000000),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              zhContent(badge),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                height: 1.2,
              ),
            ),
          ),
        ),
    ],
  );
}

class VipBadge extends StatelessWidget {
  const VipBadge({super.key});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
    decoration: BoxDecoration(
      color: vipGold,
      borderRadius: BorderRadius.circular(6),
    ),
    child: const Text(
      'VIP',
      style: TextStyle(
        color: onVipGold,
        fontSize: 11,
        fontWeight: FontWeight.w800,
        height: 1.2,
      ),
    ),
  );
}

/// 首字頭像佔位（fix26）：演員／女優冇頭像或者載入失敗時
/// 顯示名第一個字，唔出 movie 圖示、唔出 refresh 掣扮 reload。
/// 各頭像位置共用呢個 widget，樣式一致。
class InitialAvatar extends StatelessWidget {
  const InitialAvatar({super.key, required this.name, this.fontSize = 22});
  final String name;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final trimmed = name.trim();
    return DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            colors.primaryContainer.withValues(alpha: 0.55),
            colors.primaryContainer.withValues(alpha: 0.3),
          ],
        ),
        border: Border.all(color: colors.primary.withValues(alpha: 0.35)),
      ),
      child: Center(
        child: Text(
          trimmed.isEmpty ? '?' : String.fromCharCode(trimmed.runes.first),
          style: TextStyle(
            fontSize: fontSize,
            fontWeight: FontWeight.w700,
            color: colors.onPrimaryContainer,
          ),
        ),
      ),
    );
  }
}

class DramaCover extends StatelessWidget {
  const DramaCover({
    super.key,
    required this.drama,
    this.radius = 12,
    this.details = true,
    this.rank,
    this.showScore = false,
    this.exploreBlur = false,
    this.placeholder,
    this.retryable = true,
  });
  final Drama drama;
  final double radius;
  final bool details;
  final bool exploreBlur;
  final bool showScore;
  final int? rank;

  /// 自訂佔位（fix26）：頭像位置傳 InitialAvatar，冇圖／
  /// 載入失敗都出首字，唔出預設 movie 圖示。
  final Widget? placeholder;

  /// false 時載入失敗直接出 placeholder，唔出 refresh 掣
  /// （頭像位置用；自動重試亦一併停，見 CoverImage）。
  final bool retryable;
  static const imagesDisabled = bool.fromEnvironment('DISABLE_REMOTE_IMAGES');

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final placeholder =
        this.placeholder ??
        ColoredBox(
          color: colors.surfaceContainerHighest,
          child: Center(
            child: Icon(
              Icons.movie_creation_outlined,
              size: 36,
              color: colors.onSurfaceVariant,
            ),
          ),
        );
    Widget image = Stack(
      fit: StackFit.expand,
      children: [
        placeholder,
        if (!imagesDisabled && drama.id.isNotEmpty)
          CoverImage(
            key: ValueKey(drama.id), // fix25：cover 換 URL 唔重建，舊圖留住等新圖載完先換，唔閃。
            drama: drama,
            repository: AppScope.of(context).repository,
            placeholder: placeholder,
            retryable: retryable,
            // 潮流AV 等來源的縮圖是橫幅 DVD 封面（主體在右邊三分一），2:3 直身
            // 卡片置中裁切會切走主體；模組在 manifest 申報 coverAlign 後
            // 按申報方向裁切，顯示對應部分。其他來源的封面維持置中。
            alignment: _coverAlignment(drama.source),
          ),
      ],
    );
    final blurred =
        (CoverBlurScope.of(context)?.blurs(drama, explore: exploreBlur) ??
            false) ||
        (AdultCoverBlurScope.of(context)?.blurs(drama) ?? false);
    image = ImageFiltered(
      enabled: blurred,
      imageFilter: ImageFilter.blur(
        sigmaX: 16,
        sigmaY: 16,
        tileMode: TileMode.clamp,
      ),
      child: image,
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Stack(
        fit: StackFit.expand,
        children: [
          image,
          if (details)
            const IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.center,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Color(0xC7000000)],
                  ),
                ),
              ),
            ),
          if (details && (drama.badge.isNotEmpty || drama.episodes > 0))
            Positioned(
              left: 9,
              bottom: 9,
              child: Text(
                zhContent(
                  drama.badge.isNotEmpty
                      ? drama.badge
                      : '共 ${drama.episodes} ${drama.episodeUnit}',
                ),
                style: const TextStyle(color: Colors.white, fontSize: 12),
              ),
            ),
          if (details && showScore && drama.score.isNotEmpty)
            Positioned(
              right: 9,
              bottom: 9,
              child: Text(
                drama.score,
                style: const TextStyle(
                  color: Color(0xFFFFC542),
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          if (details && drama.vip)
            Positioned(
              left: rank == null ? 8 : null,
              right: rank == null ? null : 8,
              top: 8,
              child: const VipBadge(),
            ),
          if (rank case final rank?)
            Positioned(left: 0, top: 0, child: RankBadge(rank: rank)),
          if (details && drama.badges.isNotEmpty)
            Positioned(
              left: 8,
              // 左上角已有 RankBadge（左上）或 VipBadge（無 rank 時左上）
              // 就向下讓位，避免重疊。
              top: (rank != null || drama.vip) ? 34 : 8,
              child: VersionBadges(badges: drama.badges),
            ),
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(radius),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.16),
                  width: 0.8,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class RankBadge extends StatelessWidget {
  const RankBadge({super.key, required this.rank});
  final int rank;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final top = rank <= 3;
    return Container(
      constraints: const BoxConstraints(minWidth: 28),
      height: 26,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: !top
            ? const Color(0x8C000000)
            : theme.brightness == Brightness.dark
            ? theme.colorScheme.inversePrimary
            : theme.colorScheme.primary,
        borderRadius: const BorderRadius.only(bottomRight: Radius.circular(10)),
      ),
      child: Text(
        '$rank',
        style: TextStyle(
          color: Colors.white,
          fontSize: top ? 15 : 13,
          fontWeight: FontWeight.w800,
          height: 1,
        ),
      ),
    );
  }
}

class CoverImage extends StatefulWidget {
  const CoverImage({
    super.key,
    required this.drama,
    required this.repository,
    required this.placeholder,
    this.retryable = true,
    this.alignment = Alignment.center,
  });
  final Drama drama;
  final AppRepository repository;
  final Widget placeholder;
  final bool retryable;
  final AlignmentGeometry alignment;

  @override
  State<CoverImage> createState() => _CoverImageState();
}

/// 封面解碼闊度：跟顯示闊度 × DPR，下限 440（細卡維持細解碼，
/// 同舊寫死值一樣），上限 1600（詳情大圖唔再被 440 拖糊）。
/// 按 64 分桶，視窗拉闊拉窄唔會逐像素重解碼。
@visibleForTesting
int coverDecodeWidth(double displayWidth, double devicePixelRatio) {
  if (!displayWidth.isFinite || displayWidth <= 0) return 440;
  final ratio = devicePixelRatio.isFinite && devicePixelRatio > 0
      ? devicePixelRatio
      : 1.0;
  final bucketed = (displayWidth * ratio / 64).ceil() * 64;
  return math.min(1600, math.max(440, bucketed));
}

class _CoverImageState extends State<CoverImage> {
  CoverRequest? _request;
  Future<String>? _file;
  String? _known;
  int _revision = 0;
  bool _failed = false;
  int _autoRetries = 0;
  Timer? _autoRetryTimer;
  bool _retryOnFailure = false;
  bool _retryQueued = false;
  String? _failedPath;
  String? _lastPath; // fix25：上一張已載入圖，換圖期間繼續顯示。

  @override
  void initState() {
    super.initState();
    _revision = widget.repository.catalogUpdates.coverRevision(widget.drama.id);
    widget.repository.catalogUpdates.addListener(_metadataChanged);
    _load();
  }

  @override
  void didUpdateWidget(covariant CoverImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repository != widget.repository) {
      oldWidget.repository.catalogUpdates.removeListener(_metadataChanged);
      widget.repository.catalogUpdates.addListener(_metadataChanged);
    }
    if (oldWidget.repository != widget.repository ||
        oldWidget.drama.source != widget.drama.source ||
        oldWidget.drama.id != widget.drama.id ||
        oldWidget.drama.cover != widget.drama.cover) {
      _autoRetryTimer?.cancel();
      _autoRetries = 0;
      _failed = _retryOnFailure = false;
      _failedPath = null;
      _revision = widget.repository.catalogUpdates.coverRevision(
        widget.drama.id,
      );
      _load();
    }
  }

  @override
  void dispose() {
    _autoRetryTimer?.cancel();
    _request?.cancel();
    widget.repository.catalogUpdates.removeListener(_metadataChanged);
    super.dispose();
  }

  void _load() {
    _request?.cancel();
    _request = null;
    _known = widget.repository.knownCover(widget.drama) ?? _lastPath;
    _file = CoverLoader.cached(widget.repository, widget.drama);
    // FutureBuilder 下一幀先聽；快失敗唔 ignore 會變 unhandled error。
    _file?.ignore();
    if (_file != null) return;
    final request = _request = CoverLoader.request(
      widget.repository,
      widget.drama,
    );
    _file = request.file..ignore();
  }

  void _metadataChanged() {
    final revision = widget.repository.catalogUpdates.coverRevision(
      widget.drama.id,
    );
    if (revision == _revision) return;
    _revision = revision;
    _retryOnFailure = true;
    if (_failed) _queueRetry();
  }

  void _queueRetry() {
    if (_retryQueued || !_retryOnFailure) return;
    _retryQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _retryQueued = false;
      if (!mounted || !_retryOnFailure) return;
      _retryOnFailure = false;
      _retry(_failedPath);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _retry(String? path) async {
    if (path != null) {
      // 解碼闊度跟顯示尺寸分桶，同一檔案可能以多個桶入快取，
      // 重試時逐桶 evict，唔好留低舊圖。
      for (
        var width = 440;
        width <= 1600;
        width = width == 440 ? 448 : width + 64
      ) {
        await ResizeImage.resizeIfNeeded(
          width,
          null,
          FileImage(File(path)),
        ).evict();
      }
    }
    if (!mounted) return;
    _request?.cancel();
    setState(() {
      _request = null;
      _known = null;
      _failed = _retryOnFailure = false;
      _failedPath = null;
      _file = widget.repository.cover(
        widget.repository.catalogUpdates.current(widget.drama),
        force: true,
      )..ignore();
    });
  }

  Widget _failure(String? path) {
    _failed = true;
    _failedPath = path;
    if (_retryOnFailure) _queueRetry();
    // 失敗唔好記死：自動重試最多 3 次（2／6／15 秒退避），
    // 連續開詳情觸發 CDN 限流嗰陣等佢回氣先出返劇照／封面，
    // 唔使用戶撳刷新。次數有上限，唔無限打站。
    if (_autoRetries < 3 && widget.retryable) {
      final delay = const [2, 6, 15][_autoRetries];
      _autoRetries++;
      _autoRetryTimer?.cancel();
      _autoRetryTimer = Timer(Duration(seconds: delay), () {
        if (mounted && _failed) unawaited(_retry(_failedPath));
      });
    }
    if (!widget.retryable) return widget.placeholder;
    return Center(
      child: IconButton(
        tooltip: zh('重试海报'),
        onPressed: () => _retry(path),
        icon: Icon(
          Icons.refresh_rounded,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<String>(
    future: _file,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        final known = _known ?? _lastPath;
        return known == null ? widget.placeholder : _image(known);
      }
      if (snapshot.hasError || !snapshot.hasData) {
        final last = _lastPath;
        return last == null ? _failure(null) : _image(last);
      }
      _lastPath = snapshot.data;
      return _image(snapshot.data!);
    },
  );

  Widget _image(String path) => LayoutBuilder(
    builder: (context, constraints) => Image.file(
      File(path),
      fit: BoxFit.cover,
      alignment: widget.alignment,
      cacheWidth: coverDecodeWidth(
        constraints.hasBoundedWidth ? constraints.maxWidth : 0,
        MediaQuery.devicePixelRatioOf(context),
      ),
      excludeFromSemantics: true,
      gaplessPlayback: true,
      frameBuilder: _lastPath == null ? fadeInFrameBuilder : null,
      errorBuilder: (_, _, _) => _failure(path),
    ),
  );
}

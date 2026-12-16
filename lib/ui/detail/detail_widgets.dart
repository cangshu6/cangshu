part of 'detail_page.dart';

class _GroupChip extends StatelessWidget {
  const _GroupChip({
    super.key,
    required this.label,
    required this.selected,
    required this.metrics,
    required this.onPressed,
  });
  final String label;
  final bool selected;
  final _Metrics metrics;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final m = metrics;
    final radius = BorderRadius.circular(m.chipRadius);
    return FocusRing(
      radius: m.chipRadius,
      child: Semantics(
        button: true,
        selected: selected,
        child: DecoratedBox(
          decoration: glassCellDecoration(
            context,
            selected: selected,
            borderRadius: radius,
          ),
          child: Material(
            type: MaterialType.transparency,
            borderRadius: radius,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onPressed,
              child: Center(
                widthFactor: 1,
                heightFactor: 1,
                child: SizedBox(
                  height: m.chip,
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: m.chipPadding),
                    child: Center(
                      widthFactor: 1,
                      child: Text(
                        label,
                        style: TextStyle(
                          fontSize: m.chipText,
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.w500,
                          color: selected
                              ? colors.onPrimaryContainer
                              : colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _EpisodeCell extends StatelessWidget {
  const _EpisodeCell({
    super.key,
    required this.episode,
    required this.named,
    this.comic = false,
    required this.metrics,
    required this.current,
    required this.watched,
    required this.onPressed,
  });
  final Episode episode;
  final bool named;
  final bool comic;
  final _Metrics metrics;
  final bool current;
  final bool watched;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final radius = BorderRadius.circular(metrics.cellRadius);
    final style = TextStyle(
      fontSize: metrics.cellText,
      fontWeight: current
          ? FontWeight.w800
          : watched
          ? FontWeight.w400
          : FontWeight.w600,
      color: current
          ? colors.onPrimaryContainer
          : watched
          ? colors.onSurfaceVariant
          : colors.onSurface,
    );
    return FocusRing(
      radius: metrics.cellRadius,
      child: Semantics(
        button: true,
        label:
            '${comic
                ? zhContent(episode.title)
                : named
                ? zhContent(episode.label)
                : '第 ${episode.number} 集'}'
            '${episode.vip ? '，VIP' : ''}',
        excludeSemantics: true,
        child: DecoratedBox(
          decoration: glassCellDecoration(
            context,
            selected: current,
            borderRadius: radius,
          ),
          child: Material(
            type: MaterialType.transparency,
            borderRadius: radius,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onPressed,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (named)
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        14,
                        0,
                        episode.vip ? 36 : 14,
                        0,
                      ),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          zhContent(episode.label),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: style,
                        ),
                      ),
                    )
                  else
                    Center(child: Text('${episode.number}', style: style)),
                  if (episode.vip)
                    Positioned(
                      right: 5,
                      top: 4,
                      child: Text(
                        'VIP',
                        style: TextStyle(
                          fontSize: metrics.cellText - 7,
                          fontWeight: FontWeight.w800,
                          color: dark ? vipGold : const Color(0xFFB08200),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DescriptionDialog extends StatefulWidget {
  const _DescriptionDialog({required this.drama});
  final Drama drama;

  @override
  State<_DescriptionDialog> createState() => _DescriptionDialogState();
}

class _DescriptionDialogState extends State<_DescriptionDialog> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(KeyEvent event) {
    final step = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp => -120.0,
      LogicalKeyboardKey.arrowDown => 120.0,
      _ => null,
    };
    if (event is KeyUpEvent || step == null) return KeyEventResult.ignored;
    if (_scroll.hasClients) {
      final position = _scroll.position;
      _scroll.animateTo(
        (position.pixels + step).clamp(0, position.maxScrollExtent),
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOut,
      );
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (_, event) => _onKey(event),
    child: AlertDialog(
      title: Text(zhContent(widget.drama.title)),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          controller: _scroll,
          child: Text(
            zhContent(widget.drama.description),
            style: const TextStyle(fontSize: 16, height: 1.7),
          ),
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(),
            child: Text(zh('关闭')),
          ),
        ),
      ],
    ),
  );
}

/// 演員頭像：模組有畀 avatar 就直接用；冇就經外部補完
/// （cast_avatar.dart）按演員名查詢，未有結果前顯示首字佔位，
/// 唔阻礙詳情頁渲染。
class _CastAvatar extends StatefulWidget {
  const _CastAvatar({
    super.key,
    required this.member,
    required this.store,
    this.adult = false,
    this.webdav = false,
  });

  final CastMember member;
  final LocalStore store;

  /// 內容係限制級（站源 adult 旗標）：決定頭像查詢鏈
  /// （限制級行 gfriends → ThePornDB，正常行
  /// TMDB → Wikipedia）。
  final bool adult;

  /// WebDAV 站源：行 WebDAV 專用鏈（gfriends → TMDB，
  /// 冇就首字佔位），ThePornDB／Wikipedia 唔行。
  final bool webdav;

  @override
  State<_CastAvatar> createState() => _CastAvatarState();
}

class _CastAvatarState extends State<_CastAvatar> {
  String? _url;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_CastAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.member.name != widget.member.name ||
        oldWidget.member.avatar != widget.member.avatar ||
        oldWidget.adult != widget.adult ||
        oldWidget.webdav != widget.webdav) {
      _load();
    }
  }

  void _load() {
    final member = widget.member;
    if (member.avatar.isNotEmpty) {
      _url = member.avatar;
      return;
    }
    final cached = widget.store.castAvatarCached(
      member.name,
      webdav: widget.webdav,
    );
    if (cached != null && cached.isNotEmpty) {
      _url = cached;
      return;
    }
    // 冇快取或只有負快取：詳情頁載入即重查一次（負快取唔再
    // 鎖死 7 日），查到先換相，未查到維持 placeholder。
    _url = null;
    castAvatarResolver(widget.store)
        .resolve(
          member.name,
          forceRefreshNegative: true,
          adult: widget.adult,
          webdav: widget.webdav,
        )
        .then((url) {
          if (mounted && url != null) setState(() => _url = url);
        })
        // 查詢出錯就維持 placeholder，唔好變 unhandled error。
        .catchError((_) {});
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final name = widget.member.name;
    final initial = name.isEmpty ? '?' : String.fromCharCode(name.runes.first);
    final placeholder = DecoratedBox(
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
          initial,
          style: TextStyle(
            fontSize: 24,
            fontWeight: FontWeight.w700,
            color: colors.onPrimaryContainer,
          ),
        ),
      ),
    );
    final url = _url;
    if (url == null || url.isEmpty) return placeholder;
    return Image.network(
      url,
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => placeholder,
    );
  }
}

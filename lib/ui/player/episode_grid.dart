import 'dart:async';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../models.dart';
import '../../zh_script.dart';
import '../theme/motion.dart';
import '../widgets/cover_image.dart';
import '../widgets/glass.dart';

const _cellHeight = 48.0;
const _cellGap = 8.0;
const _rowExtent = _cellHeight + _cellGap;
const _listTop = 14.0;

class EpisodeGrid extends StatefulWidget {
  const EpisodeGrid({
    super.key,
    required this.episodes,
    required this.current,
    required this.selecting,
    required this.selected,
    required this.onSelectionChanged,
    required this.onPick,
    this.touch = false,
    this.header,
    this.downloaded = const {},
    this.downloading = const {},
    this.minCellWidth,
    this.inset = 16,
  });
  final List<Episode> episodes;
  final int current;
  final bool selecting;
  final Set<int> selected;
  final VoidCallback onSelectionChanged;
  final ValueChanged<int> onPick;
  final bool touch;
  final Widget? header;
  final Set<int> downloaded;
  final Set<int> downloading;
  final double? minCellWidth;
  final double inset;

  @override
  State<EpisodeGrid> createState() => _EpisodeGridState();
}

class _EpisodeGridState extends State<EpisodeGrid> {
  final _scroll = ScrollController();
  final _headerKey = GlobalKey();
  bool? _dragAdds;
  int _dragAnchor = 0;
  Set<int> _dragBase = const {};
  Offset? _dragPoint;
  Timer? _autoScroll;
  double _gridWidth = 0;
  double _gridHeight = 0;
  int _columns = 5;
  int _revealed = -1;
  String? _selectedLine;
  String _lineKey = '';
  // 當前顯示嘅全域集索引清單（線路過濾後）；冇分組時係全部。
  List<int> _visible = const [];

  static final _linePrefix = RegExp(
    r'^\s*([^·•・\-—_]{1,20}?)\s*[·•・\-—_]\s*(.+)$',
  );

  ({String line, String rest})? _parseLine(String title) {
    final match = _linePrefix.firstMatch(title.trim());
    if (match == null) return null;
    final line = match.group(1)!.trim();
    final rest = match.group(2)!.trim();
    if (rest.isEmpty) return null;
    if (!line.contains('线路') &&
        !line.contains('線路') &&
        !line.contains('线') &&
        !line.contains('線') &&
        !line.contains('源')) {
      return null;
    }
    return (line: line, rest: rest);
  }

  /// 線路分組（同詳情頁語義）：≥2條線路且帶前綴過半先激活。
  List<({String name, List<int> indices})> _lineGroups() {
    final order = <String>[];
    final byLine = <String, List<int>>{};
    var prefixed = 0;
    for (var i = 0; i < _episodes.length; i++) {
      final parsed = _parseLine(_episodes[i].title);
      final name = parsed?.line ?? '其他';
      if (parsed != null) prefixed++;
      if (!byLine.containsKey(name)) order.add(name);
      byLine.putIfAbsent(name, () => []).add(i);
    }
    final lines = order.where((name) => name != '其他').length;
    if (lines < 2 || prefixed * 2 <= _episodes.length) return const [];
    return [for (final name in order) (name: name, indices: byLine[name]!)];
  }

  ({String name, List<int> indices})? _activeLine(
    List<({String name, List<int> indices})> groups,
  ) {
    if (groups.isEmpty) return null;
    final key = '${_episodes.length}:${_episodes.isEmpty ? '' : _episodes.first.id}';
    if (key != _lineKey) {
      _lineKey = key;
      _selectedLine = null;
    }
    for (final group in groups) {
      if (group.name == _selectedLine) return group;
    }
    for (final group in groups) {
      if (group.indices.contains(widget.current)) return group;
    }
    return groups.first;
  }

  List<Episode> get _episodes => widget.episodes;
  Set<int> get _selected => widget.selected;
  bool _locked(int index) =>
      widget.downloaded.contains(index) || widget.downloading.contains(index);

  @override
  void didUpdateWidget(EpisodeGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.selecting) _dragEnd();
  }

  @override
  void dispose() {
    _autoScroll?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  bool _hasChips = false;
  double get _top =>
      _listTop +
      (_headerKey.currentContext?.size?.height ?? 0) +
      (_hasChips ? 44 : 0);

  double get _cellWidth =>
      (_gridWidth - widget.inset * 2 - _cellGap * (_columns - 1)) / _columns;

  int? _hit(Offset point, {bool exact = false}) {
    if (_visible.isEmpty || !_scroll.hasClients) return null;
    final pitch = _cellWidth + _cellGap;
    final x = point.dx - widget.inset;
    final y = point.dy + _scroll.offset - _top;
    if (exact &&
        (x < 0 ||
            y < 0 ||
            x >= pitch * _columns ||
            x % pitch > _cellWidth ||
            y % _rowExtent > _cellHeight)) {
      return null;
    }
    final rows = (_visible.length / _columns).ceil();
    final column = (x / pitch).floor().clamp(0, _columns - 1);
    final row = (y / _rowExtent).floor().clamp(0, rows - 1);
    final pos = row * _columns + column;
    if (pos < _visible.length) return pos;
    return exact ? null : _visible.length - 1;
  }

  void _mark(int index) {
    final adds = _dragAdds;
    if (adds == null) return;
    final first = index < _dragAnchor ? index : _dragAnchor;
    final last = index < _dragAnchor ? _dragAnchor : index;
    final range = [
      for (var pos = first; pos <= last; pos++)
        if (pos < _visible.length && !_locked(_visible[pos])) _visible[pos],
    ];
    _selected
      ..clear()
      ..addAll(_dragBase);
    adds ? _selected.addAll(range) : _selected.removeAll(range);
    widget.onSelectionChanged();
  }

  void _toggle(int index) {
    if (_locked(index)) return;
    if (!_selected.remove(index)) _selected.add(index);
    widget.onSelectionChanged();
  }

  void _dragStart(Offset point) {
    final index = _hit(point, exact: true);
    if (index == null) return;
    _dragAdds = !_selected.contains(_visible[index]);
    _dragAnchor = index;
    _dragBase = Set.of(_selected);
    _dragPoint = point;
    _mark(index);
  }

  void _dragMove(Offset point) {
    if (_dragAdds == null) return;
    _dragPoint = point;
    final index = _hit(point);
    if (index != null) _mark(index);
    if (_edgeSpeed(point.dy) != 0) {
      _autoScroll ??= Timer.periodic(
        const Duration(milliseconds: 16),
        (_) => _autoScrollTick(),
      );
    }
  }

  void _dragEnd() {
    _dragAdds = null;
    _dragPoint = null;
    _autoScroll?.cancel();
    _autoScroll = null;
  }

  double _edgeSpeed(double y) {
    const zone = 64.0;
    final depth = y < zone
        ? y - zone
        : y > _gridHeight - zone
        ? y - (_gridHeight - zone)
        : 0.0;
    if (depth == 0) return 0;
    final t = (depth.abs() / zone).clamp(0.0, 2.0) / 2;
    return depth.sign * (120 + 1700 * t * t);
  }

  void _autoScrollTick() {
    final point = _dragPoint;
    final speed = point == null ? 0.0 : _edgeSpeed(point.dy);
    if (speed == 0 || !_scroll.hasClients) {
      _autoScroll?.cancel();
      _autoScroll = null;
      return;
    }
    final position = _scroll.position;
    final next = (position.pixels + speed * .016).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (next == position.pixels) return;
    _scroll.jumpTo(next);
    final index = _hit(point!);
    if (index != null) _mark(index);
  }

  void _reveal({required bool animate}) {
    if (!mounted || !_scroll.hasClients || widget.current < 0) return;
    final pos = _visible.indexOf(widget.current);
    if (pos < 0) return;
    final top = _top + pos ~/ _columns * _rowExtent;
    final position = _scroll.position;
    final view = position.viewportDimension;
    if (top >= position.pixels && top + _cellHeight <= position.pixels + view) {
      return;
    }
    final target = (top - (view - _cellHeight) / 3).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (animate) {
      unawaited(
        _scroll.animateTo(
          target,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        ),
      );
    } else {
      _scroll.jumpTo(target);
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      _gridWidth = constraints.maxWidth;
      _gridHeight = constraints.maxHeight;
      final named = episodesNamed(_episodes);
      _columns = switch (widget.minCellWidth) {
        _ when named => 1,
        null => 5,
        final minimum => max(
          1,
          ((_gridWidth - widget.inset * 2 + _cellGap) / (minimum + _cellGap))
              .floor(),
        ),
      };
      if (_revealed != widget.current) {
        final animate = _revealed >= 0;
        _revealed = widget.current;
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _reveal(animate: animate),
        );
      }
      final selecting = widget.selecting;
      final groups = _lineGroups();
      final active = _activeLine(groups);
      _hasChips = active != null;
      _visible =
          active?.indices ??
          [for (var i = 0; i < _episodes.length; i++) i];
      final rows = SliverFixedExtentList(
        itemExtent: _rowExtent,
        delegate: SliverChildBuilderDelegate(
          childCount: (_visible.length / _columns).ceil(),
          (context, row) => Padding(
            padding: const EdgeInsets.only(bottom: _cellGap),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: _cellGap,
              children: [
                for (
                  var pos = row * _columns;
                  pos < (row + 1) * _columns;
                  pos++
                )
                  Expanded(
                    child: pos < _visible.length
                        ? _EpisodeCell(
                            episode: _episodes[_visible[pos]],
                            label: active == null
                                ? null
                                : _parseLine(
                                        _episodes[_visible[pos]].title,
                                      )?.rest ??
                                      _episodes[_visible[pos]].label,
                            named: named,
                            current: _visible[pos] == widget.current,
                            watched: _visible[pos] < widget.current,
                            selected: selecting
                                ? _selected.contains(_visible[pos])
                                : null,
                            marker: widget.downloaded.contains(_visible[pos])
                                ? Icons.check_rounded
                                : widget.downloading.contains(_visible[pos])
                                ? Icons.arrow_downward_rounded
                                : null,
                            onPressed: _locked(_visible[pos])
                                ? null
                                : !selecting
                                ? () => widget.onPick(_visible[pos])
                                : widget.touch
                                ? () => _toggle(_visible[pos])
                                : null,
                          )
                        : const SizedBox.shrink(),
                  ),
              ],
            ),
          ),
        ),
      );
      final list = CustomScrollView(
        controller: _scroll,
        slivers: [
          if (widget.header case final header?)
            SliverToBoxAdapter(
              child: KeyedSubtree(key: _headerKey, child: header),
            ),
          if (active != null)
            SliverToBoxAdapter(
              child: SizedBox(
                height: 44,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: EdgeInsets.fromLTRB(widget.inset, 8, widget.inset, 0),
                  itemCount: groups.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 8),
                  itemBuilder: (context, i) {
                    final selected = groups[i].name == active.name;
                    final colors = Theme.of(context).colorScheme;
                    return ChoiceChip(
                      label: Text(zh(groups[i].name)),
                      selected: selected,
                      onSelected: (_) {
                        setState(() => _selectedLine = groups[i].name);
                        if (_scroll.hasClients) _scroll.jumpTo(0);
                      },
                      selectedColor: colors.primaryContainer,
                      labelStyle: TextStyle(
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: selected
                            ? colors.onPrimaryContainer
                            : colors.onSurfaceVariant,
                      ),
                      visualDensity: VisualDensity.compact,
                    );
                  },
                ),
              ),
            ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              widget.inset,
              _listTop,
              widget.inset,
              8,
            ),
            sliver: rows,
          ),
        ],
      );
      if (widget.touch) {
        return GestureDetector(
          dragStartBehavior: DragStartBehavior.down,
          onHorizontalDragStart: selecting
              ? (details) => _dragStart(details.localPosition)
              : null,
          onHorizontalDragUpdate: selecting
              ? (details) => _dragMove(details.localPosition)
              : null,
          onHorizontalDragEnd: selecting ? (_) => _dragEnd() : null,
          onHorizontalDragCancel: selecting ? _dragEnd : null,
          child: list,
        );
      }
      return Listener(
        onPointerDown: selecting
            ? (event) => _dragStart(event.localPosition)
            : null,
        onPointerMove: selecting
            ? (event) => _dragMove(event.localPosition)
            : null,
        onPointerUp: (_) => _dragEnd(),
        onPointerCancel: (_) => _dragEnd(),
        child: list,
      );
    },
  );
}

class _EpisodeCell extends StatelessWidget {
  const _EpisodeCell({
    required this.episode,
    required this.named,
    required this.current,
    required this.watched,
    required this.selected,
    required this.onPressed,
    this.marker,
    this.label,
  });
  final Episode episode;
  final bool named;
  final bool current;
  final bool watched;
  final bool? selected;
  final VoidCallback? onPressed;
  final IconData? marker;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final foreground = current
        ? colors.onPrimaryContainer
        : watched || marker != null
        ? colors.onSurfaceVariant
        : colors.onSurface;
    final radius = BorderRadius.circular(12);
    final style = TextStyle(
      fontSize: 15,
      fontWeight: current ? FontWeight.w700 : FontWeight.w500,
      color: foreground,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Semantics(
      button: true,
      selected: selected ?? current,
      label:
          '${label ?? (named ? episode.label : '第 ${episode.number} 集')}'
          '${episode.vip ? '，VIP' : ''}'
          '${marker == null
              ? ''
              : marker == Icons.check_rounded
              ? zh('，已下载')
              : zh('，下载中')}',
      excludeSemantics: true,
      child: AnimatedContainer(
        duration: Motion.of(context, Motion.short),
        curve: Motion.standard,
        decoration: glassCellDecoration(
          context,
          selected: current,
          borderRadius: radius,
        ),
        foregroundDecoration: ShapeDecoration(
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: BorderSide(
              color: selected == true
                  ? colors.primary
                  : colors.primary.withValues(alpha: 0),
              width: 2,
            ),
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          shape: RoundedRectangleBorder(borderRadius: radius),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Padding(
                  padding: named || label != null
                      ? EdgeInsets.fromLTRB(
                          marker == null ? 14 : 24,
                          0,
                          episode.vip ? 34 : 14,
                          0,
                        )
                      : EdgeInsets.zero,
                  child: Row(
                    mainAxisAlignment: named || label != null
                        ? MainAxisAlignment.start
                        : MainAxisAlignment.center,
                    spacing: 4,
                    children: [
                      if (current)
                        Icon(
                          Icons.equalizer_rounded,
                          size: 14,
                          color: foreground,
                        ),
                      if (named || label != null)
                        Expanded(
                          child: Text(
                            zhContent(label ?? episode.label),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: style,
                          ),
                        )
                      else
                        Text('${episode.number}', style: style),
                    ],
                  ),
                ),
                if (marker case final marker?)
                  Positioned(
                    left: 6,
                    top: 6,
                    child: Icon(marker, size: 13, color: foreground),
                  ),
                if (episode.vip)
                  const Positioned(
                    right: 0,
                    top: 0,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: vipGold,
                        borderRadius: BorderRadius.only(
                          topRight: Radius.circular(12),
                          bottomLeft: Radius.circular(6),
                        ),
                      ),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 1,
                        ),
                        child: Text(
                          'VIP',
                          style: TextStyle(
                            fontSize: 9,
                            height: 12 / 9,
                            fontWeight: FontWeight.w800,
                            color: onVipGold,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

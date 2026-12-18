import 'package:flutter/material.dart';

import '../../download_collections.dart';
import '../../download_converter.dart';
import '../../download_overview.dart';
import '../../local_store.dart';
import '../../merge_queue.dart';
import '../../models.dart';
import '../../zh_script.dart';
import '../../source_modules.dart';
import '../app_scope.dart';
import '../shell/app_shell.dart';
import '../theme/motion.dart';
import '../widgets/cover_image.dart';
import '../widgets/drama_grid.dart';
import '../widgets/drama_tile.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/scroll_arrows.dart';
import '../widgets/status_view.dart';
import '../widgets/glass.dart';
import 'download_actions.dart';
import 'downloaded_drama_page.dart';
import 'merge_actions.dart';

typedef _View = ({
  List<DownloadJob> pending,
  List<DownloadedDrama> downloaded,
  List<SourceSite> sources,
  String source,
  Set<String>? selection,
});

class DownloadsPage extends StatefulWidget {
  const DownloadsPage({
    super.key,
    required this.store,
    required this.downloads,
    required this.converter,
    required this.merges,
  });
  final LocalStore store;
  final DownloadOverview downloads;
  final DownloadConverter converter;
  final MergeQueue merges;

  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage>
    with SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: 3, vsync: this)
    ..addListener(_tabChanged);
  final _sources = ['', '', ''];
  bool _comicKind = false;
  Set<String>? _selection;
  bool _busy = false;
  final _enteredJobs = <Object>{};

  bool get _pendingTab => _tabs.index == 0;
  bool get _downloadedTab => _tabs.index == 1;
  bool get _mergeTab => _tabs.index == 2;

  @override
  void initState() {
    super.initState();
    widget.downloads.refresh();
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  void _tabChanged() {
    if (_tabs.indexIsChanging) return;
    setState(() => _selection = null);
  }

  void _toggle(String id) => setState(() {
    final selection = {...?_selection};
    if (!selection.remove(id)) selection.add(id);
    _selection = selection;
  });

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      if (mounted) showMessage(context, zh(error.toString()));
    } finally {
      await widget.downloads.refresh();
      if (mounted) setState(() => _busy = false);
    }
  }

  void _control(DownloadJob job) => _run(
    () => AppScope.of(
      context,
    ).repository.controlDownloads(job.active ? 'pause' : 'resume', id: job.id),
  );

  void _controlAll(String command, List<DownloadJob> jobs) => _run(() async {
    final repository = AppScope.of(context).repository;
    final result = await controlDownloadJobs(repository, command, [
      for (final job in jobs) job.id,
    ]);
    if (result.failures.isNotEmpty && mounted) {
      showMessage(
        context,
        zh(
          '${result.failures.length} ${uniformEpisodeUnit(jobs.map((job) => job.drama))}未能处理：${result.failures.values.first}',
        ),
      );
    }
  });

  Future<void> _cancel(Set<String> ids) async {
    final unit = uniformEpisodeUnit([
      for (final job in _kindJobs)
        if (ids.contains(job.id)) job.drama,
    ]);
    if (ids.isEmpty ||
        !await confirmRemoval(
          context,
          title: '取消下载 ${ids.length} $unit？',
          message: '已下载的部分会一起删除。',
          action: '取消下载',
        ) ||
        !mounted) {
      return;
    }
    await _run(() => removeDownloads(context, ids.toList(), done: '已取消下载'));
    if (mounted) setState(() => _selection = null);
  }

  // 三個 tab 一律行顯示用任務：綠色模式成人下載成條隱藏
  // （chips/tab 數量跟住），背景下載照行。
  List<DownloadJob> get _kindJobs => [
    for (final job in widget.downloads.visibleJobs)
      if (job.comic == _comicKind) job,
  ];

  _View _viewFor(int index) {
    final jobs = _kindJobs;
    final sources = index == 2
        ? const <SourceSite>[]
        : downloadSources(
            index == 0
                ? pendingDownloads(jobs)
                : [
                    for (final job in jobs)
                      if (job.completed) job,
                  ],
          );
    final source = sources.any((site) => site.id == _sources[index])
        ? _sources[index]
        : '';
    bool shown(Drama drama) => source.isEmpty || drama.source == source;
    final pending = [
      for (final job in pendingDownloads(jobs))
        if (shown(job.drama)) job,
    ];
    final downloaded = [
      for (final drama in downloadedDramas(jobs))
        if (shown(drama.drama)) drama,
    ];
    return (
      pending: pending,
      downloaded: downloaded,
      sources: sources,
      source: source,
      selection: index != _tabs.index
          ? null
          : _selection?.intersection(
              index == 0
                  ? {for (final job in pending) job.id}
                  : {for (final item in downloaded) item.drama.id},
            ),
    );
  }

  Widget _page(BuildContext context, int index, _View view) => switch (index) {
    0 => _pendingList(context, view),
    1 => _downloadedGrid(context, view),
    _ when _comicKind => const StatusView(
      title: '漫画不支持合并',
      icon: Icons.menu_book_rounded,
    ),
    _ => _mergeList(context),
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.store,
      widget.downloads,
      widget.converter,
      widget.merges,
      _tabs,
    ]),
    builder: (context, _) {
      final index = _tabs.index;
      final view = _viewFor(index);
      final body = !widget.downloads.available
          ? const StatusView(
              title: '当前用户没有下载权限',
              icon: Icons.lock_outline_rounded,
            )
          : _page(context, index, view);
      final touch = switch (AppScope.formFactorOf(context)) {
        FormFactor.phone || FormFactor.pad => true,
        FormFactor.window || FormFactor.television => false,
      };
      final swiped = touch && widget.downloads.available
          ? TabBarView(
              controller: _tabs,
              physics: _selection == null
                  ? null
                  : const NeverScrollableScrollPhysics(),
              children: [
                for (var page = 0; page < _tabs.length; page++)
                  _page(context, page, page == index ? view : _viewFor(page)),
              ],
            )
          : body;
      return PopScope(
        canPop: _selection == null,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) setState(() => _selection = null);
        },
        child: AppScope.formFactorOf(context) == FormFactor.phone
            ? _phone(context, view, swiped)
            : _wide(context, view, swiped),
      );
    },
  );

  Widget _textButton(String label, VoidCallback? onPressed, {IconData? icon}) =>
      FocusRing(
        radius: 20,
        child: icon == null
            ? TextButton(onPressed: onPressed, child: Text(zh(label)))
            : TextButton.icon(
                onPressed: onPressed,
                icon: Icon(icon, size: 18),
                label: Text(zh(label)),
              ),
      );

  Widget _pauseAll(_View view, {bool icon = true}) {
    final active = [
      for (final job in view.pending)
        if (job.active) job,
    ];
    return _textButton(
      '全部暂停',
      active.isEmpty || _busy ? null : () => _controlAll('pause', active),
      icon: icon ? Icons.pause_rounded : null,
    );
  }

  Widget _resumeAll(_View view, {bool icon = true}) {
    final paused = [
      for (final job in view.pending)
        if (job.resumable) job,
    ];
    return _textButton(
      '全部继续',
      paused.isEmpty || _busy ? null : () => _controlAll('resume', paused),
      icon: icon ? Icons.play_arrow_rounded : null,
    );
  }

  Widget _retryFailed(_View view, {bool icon = true}) {
    final failed = [
      for (final job in view.pending)
        if (job.state == 'failed') job,
    ];
    return _textButton(
      '重试失败',
      failed.isEmpty || _busy ? null : () => _controlAll('resume', failed),
      icon: icon ? Icons.refresh_rounded : null,
    );
  }

  bool _editable(_View view) => _pendingTab
      ? view.pending.isNotEmpty
      : _downloadedTab && view.downloaded.isNotEmpty;

  Widget _editButton(_View view, {bool icon = true}) => _textButton(
    '编辑',
    _editable(view) ? () => setState(() => _selection = {}) : null,
    icon: icon ? Icons.check_box_outlined : null,
  );

  String _selectedTitle(Set<String> selection) {
    if (_downloadedTab) return zh('已选择 ${selection.length} 部');
    final unit = uniformEpisodeUnit([
      for (final job in _kindJobs)
        if (selection.contains(job.id)) job.drama,
    ]);
    return zh('已选择 ${selection.length} $unit');
  }

  Widget _clearMerges({bool icon = true}) => _textButton(
    '清除已结束',
    widget.merges.tasks.any((task) => task.finished)
        ? widget.merges.clearFinished
        : null,
    icon: icon ? Icons.clear_all_rounded : null,
  );

  Future<void> _mergeSelected(_View view) async {
    final groups = [
      for (final item in view.downloaded)
        if (view.selection!.contains(item.drama.id)) item.episodes,
    ];
    setState(() => _busy = true);
    final queued = await enqueueMerges(context, widget.merges, groups);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (queued) _selection = null;
    });
  }

  Future<void> _removeSelected(_View view) async {
    final items = [
      for (final item in view.downloaded)
        if (view.selection!.contains(item.drama.id)) item,
    ];
    final ids = [
      for (final item in items)
        for (final job in item.episodes) job.id,
    ];
    if (ids.isEmpty ||
        !await confirmRemoval(
          context,
          title: '删除 ${items.length} 部剧？',
          message:
              '共 ${ids.length} ${uniformEpisodeUnit(items.map((item) => item.drama))}，文件会一起删除。',
          action: '删除',
        ) ||
        !mounted) {
      return;
    }
    await _run(() => removeDownloads(context, ids, done: '已删除'));
    if (mounted) setState(() => _selection = null);
  }

  List<Widget> _selectionActions(_View view) => _downloadedTab
      ? [_mergeSelectedButton(view), _removeSelectedButton(view)]
      : [_cancelButton(view)];

  Widget _removeSelectedButton(_View view) {
    final colors = Theme.of(context).colorScheme;
    final selection = view.selection!;
    return FocusRing(
      radius: 20,
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: colors.error,
          foregroundColor: colors.onError,
        ),
        onPressed: selection.isEmpty || _busy
            ? null
            : () => _removeSelected(view),
        icon: const Icon(Icons.delete_outline_rounded, size: 18),
        label: Text(zh('删除')),
      ),
    );
  }

  Widget _mergeSelectedButton(_View view) {
    final selection = view.selection!;
    return FocusRing(
      radius: 20,
      child: FilledButton.icon(
        onPressed: selection.isEmpty || _busy
            ? null
            : () => _mergeSelected(view),
        icon: const Icon(Icons.merge_rounded, size: 18),
        label: Text(selection.isEmpty ? zh('合并') : zh('各自合并 ${selection.length} 部')),
      ),
    );
  }

  Widget _selectAll(_View view) {
    final all = _downloadedTab
        ? {for (final item in view.downloaded) item.drama.id}
        : {for (final job in view.pending) job.id};
    final everything = view.selection!.length == all.length;
    return _textButton(
      everything ? '取消全选' : '全选',
      () => setState(() => _selection = everything ? {} : all),
    );
  }

  Widget _cancelButton(_View view) {
    final colors = Theme.of(context).colorScheme;
    final selection = view.selection!;
    return FocusRing(
      radius: 20,
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: colors.error,
          foregroundColor: colors.onError,
        ),
        onPressed: selection.isEmpty || _busy ? null : () => _cancel(selection),
        icon: const Icon(Icons.close_rounded, size: 18),
        label: Text(zh('取消下载')),
      ),
    );
  }

  Widget _kindSelector(double inset) => Padding(
    padding: EdgeInsets.fromLTRB(inset, 8, inset, 0),
    child: SegmentedButton<bool>(
      segments: [
        ButtonSegment(
          value: false,
          icon: const Icon(Icons.movie_rounded, size: 18),
          label: const Text('影片'),
        ),
        ButtonSegment(
          value: true,
          icon: const Icon(Icons.menu_book_rounded, size: 18),
          label: Text(zh('漫画')),
        ),
      ],
      selected: {_comicKind},
      onSelectionChanged: (values) => setState(() {
        _comicKind = values.first;
        _selection = null;
      }),
    ),
  );

  Widget _tabBar(double inset) {
    final jobs = _kindJobs;
    final pending = pendingDownloads(jobs).length;
    final downloaded = downloadedDramas(jobs).length;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _kindSelector(inset),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: inset),
          child: TabBar(
            controller: _tabs,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            labelStyle: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
            unselectedLabelStyle: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w500,
            ),
            tabs: [
              Tab(text: pending == 0 ? zh('下载中') : zh('下载中 $pending')),
              Tab(text: downloaded == 0 ? zh('已下载') : zh('已下载 $downloaded')),
              Tab(
                text: _visibleMergeActive == 0
                    ? zh('合并')
                    : zh('合并 $_visibleMergeActive'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _phone(BuildContext context, _View view, Widget body) {
    final selection = view.selection;
    return Scaffold(
      appBar: selection == null
          ? AppBar(
              title: Text(zh('下载')),
              actions: [
                if (_pendingTab && view.pending.isNotEmpty) ...[
                  IconButton(
                    tooltip: zh('全部暂停'),
                    onPressed: view.pending.any((job) => job.active) && !_busy
                        ? () => _controlAll('pause', [
                            for (final job in view.pending)
                              if (job.active) job,
                          ])
                        : null,
                    icon: const Icon(Icons.pause_rounded),
                  ),
                  IconButton(
                    tooltip: zh('全部继续'),
                    onPressed:
                        view.pending.any((job) => job.resumable) && !_busy
                        ? () => _controlAll('resume', [
                            for (final job in view.pending)
                              if (job.resumable) job,
                          ])
                        : null,
                    icon: const Icon(Icons.play_arrow_rounded),
                  ),
                  if (view.pending.any((job) => job.state == 'failed'))
                    IconButton(
                      tooltip: zh('重试失败'),
                      onPressed: !_busy
                          ? () => _controlAll('resume', [
                              for (final job in view.pending)
                                if (job.state == 'failed') job,
                            ])
                          : null,
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                  _editButton(view, icon: false),
                ],
                if (_downloadedTab && view.downloaded.isNotEmpty)
                  _editButton(view, icon: false),
                if (_mergeTab) _clearMerges(icon: false),
                const SizedBox(width: 8),
              ],
              bottom: PreferredSize(
                preferredSize: const Size.fromHeight(96),
                child: _tabBar(4),
              ),
            )
          : AppBar(
              leading: IconButton(
                tooltip: zh('退出编辑'),
                onPressed: () => setState(() => _selection = null),
                icon: const Icon(Icons.close_rounded),
              ),
              title: Text(_selectedTitle(selection)),
              actions: [_selectAll(view), const SizedBox(width: 8)],
            ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _chipsSlot(context, _sourceChips(view, inset: 16, scroll: true)),
            Expanded(child: body),
          ],
        ),
      ),
      bottomNavigationBar: selection == null
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: SizedBox(
                  height: 48,
                  child: Row(
                    spacing: 12,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final action in _selectionActions(view))
                        Expanded(child: action),
                    ],
                  ),
                ),
              ),
            ),
    );
  }

  Widget _wide(BuildContext context, _View view, Widget body) => Scaffold(
    body: SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 24, 8),
            child: SizedBox(
              height: 48,
              child: Row(
                spacing: 8,
                children: [
                  ToggleIconSwitcher(
                    child: view.selection == null
                        ? const BackButton(key: ValueKey('back'))
                        : IconButton(
                            key: const ValueKey('close'),
                            tooltip: zh('退出编辑'),
                            onPressed: () => setState(() => _selection = null),
                            icon: const Icon(Icons.close_rounded),
                          ),
                  ),
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: FadeSwitcher(
                        duration: Motion.short,
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          view.selection == null
                              ? zh('下载')
                              : _selectedTitle(view.selection!),
                          key: ValueKey(view.selection == null),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (view.selection != null || _editable(view) || _mergeTab)
                    FadeSwitcher(
                      duration: Motion.short,
                      alignment: AlignmentDirectional.centerEnd,
                      child: view.selection != null
                          ? Row(
                              key: const ValueKey('editing'),
                              mainAxisSize: MainAxisSize.min,
                              spacing: 8,
                              children: [
                                _selectAll(view),
                                ..._selectionActions(view),
                                _textButton(
                                  '完成',
                                  () => setState(() => _selection = null),
                                ),
                              ],
                            )
                          : _pendingTab && view.pending.isNotEmpty
                          ? Row(
                              key: const ValueKey('normal'),
                              mainAxisSize: MainAxisSize.min,
                              spacing: 8,
                              children: [
                                _pauseAll(view),
                                _resumeAll(view),
                                if (view.pending.any(
                                  (job) => job.state == 'failed',
                                ))
                                  _retryFailed(view),
                                _editButton(view),
                              ],
                            )
                          : _downloadedTab && view.downloaded.isNotEmpty
                          ? KeyedSubtree(
                              key: const ValueKey('downloaded'),
                              child: _editButton(view),
                            )
                          : _mergeTab
                          ? KeyedSubtree(
                              key: const ValueKey('merges'),
                              child: _clearMerges(),
                            )
                          : const SizedBox.shrink(key: ValueKey('none')),
                    ),
                ],
              ),
            ),
          ),
          _tabBar(24),
          const SizedBox(height: 8),
          _chipsSlot(context, _sourceChips(view, inset: 24)),
          Expanded(child: body),
        ],
      ),
    ),
  );

  Widget _chipsSlot(BuildContext context, Widget? chips) => AnimatedSize(
    duration: Motion.of(context, Motion.short),
    curve: Motion.standard,
    alignment: Alignment.topCenter,
    child: chips ?? const SizedBox(width: double.infinity),
  );

  Widget? _sourceChips(
    _View view, {
    required double inset,
    bool scroll = false,
  }) {
    if (view.sources.length < 2) return null;
    Widget chip(String id, String label) => FocusRing(
      radius: 999,
      child: GlassChip(
        key: ValueKey('download-source-$id'),
        label: label,
        selected: view.source == id,
        onTap: () => setState(() => _sources[_tabs.index] = id),
      ),
    );
    final chips = [
      chip('', '全部'),
      for (final site in view.sources) chip(site.id, zhContent(site.displayName)),
    ];
    if (scroll) {
      return HorizontalScrollArrows(
        builder: (context, controller) => SingleChildScrollView(
          controller: controller,
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.fromLTRB(inset, 8, inset, 4),
          child: Row(spacing: 8, children: chips),
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 8, inset, 4),
      child: Wrap(spacing: 8, runSpacing: 8, children: chips),
    );
  }

  Widget _pendingList(BuildContext context, _View view) => FadeSwitcher(
    scale: true,
    child: KeyedSubtree(
      key: ValueKey(view.pending.isEmpty),
      child: _pendingBody(context, view),
    ),
  );

  Widget _pendingBody(BuildContext context, _View view) {
    if (view.pending.isEmpty) {
      return StatusView(
        title: '没有正在下载的剧集',
        message: _missingHint(context),
        icon: Icons.download_rounded,
      );
    }
    final phone = AppScope.formFactorOf(context) == FormFactor.phone;
    final inset = phone ? 16.0 : 24.0;
    final counts = <String, int>{};
    for (final job in view.pending) {
      counts[job.state] = (counts[job.state] ?? 0) + 1;
    }
    final summary = [
      for (final (state, label) in const [
        ('downloading', '下载中'),
        ('converting', '处理中'),
        ('queued', '等待'),
        ('paused', '已暂停'),
        ('failed', '失败'),
      ])
        if (counts[state] case final count?) '$label $count',
    ].join(' · ');
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(inset, 8, inset, 32),
      itemCount: view.pending.length + 1,
      separatorBuilder: (_, index) => SizedBox(height: index == 0 ? 4 : 8),
      itemBuilder: (context, index) => index == 0
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(
                zh(summary),
                style: TextStyle(
                  fontSize: 13,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            )
          : EnterOnce(
              key: ValueKey(view.pending[index - 1].id),
              id: view.pending[index - 1].id,
              played: _enteredJobs,
              index: index - 1,
              child: _JobRow(
                key: ValueKey(view.pending[index - 1].id),
                job: view.pending[index - 1],
                conversion: widget.converter.progressOf(
                  view.pending[index - 1].id,
                ),
                selected: view.selection?.contains(view.pending[index - 1].id),
                busy: _busy,
                onToggle: () => _toggle(view.pending[index - 1].id),
                onSelect: () =>
                    setState(() => _selection = {view.pending[index - 1].id}),
                onControl: () => _control(view.pending[index - 1]),
              ),
            ),
    );
  }

  String? _missingHint(BuildContext context) => missingSourceHint(
    {
      // 綠色模式：成人/判斷唔到嘅缺源下載唔入提示數量。
      for (final entry
          in AppScope.of(context).repository.missingSourceDownloads().entries)
        if (widget.store.recordSourceVisible(
          entry.key,
          unknownVisible: false,
        ))
          entry.key: entry.value,
    },
    '集下载',
  );

  /// 合併任務顯示清單：綠色模式成人源合併任務成條隱藏。
  List<MergeTask> get _visibleMergeTasks => [
    for (final task in widget.merges.tasks.reversed)
      if (widget.store.recordSourceVisible(
        task.drama.source,
        unknownVisible: false,
      ))
        task,
  ];

  int get _visibleMergeActive =>
      _visibleMergeTasks.where((task) => !task.finished).length;

  Widget _mergeList(BuildContext context) {
    final tasks = _visibleMergeTasks;
    if (tasks.isEmpty) {
      return const StatusView(
        title: '没有合并任务',
        message: '在已下载的剧集里选择多集，或在「已下载」点「编辑」合并整部剧',
        icon: Icons.merge_rounded,
      );
    }
    final inset = AppScope.formFactorOf(context) == FormFactor.phone
        ? 16.0
        : 24.0;
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(inset, 12, inset, 32),
      itemCount: tasks.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) => _MergeRow(
        key: ValueKey(tasks[index].id),
        task: tasks[index],
        onCancel: () => widget.merges.cancel(tasks[index]),
      ),
    );
  }

  (int, double, double) _grid(BuildContext context, double width) {
    final landscape = widget.store.coverCardAspect == 'landscape';
    if (AppScope.formFactorOf(context) == FormFactor.phone) {
      return (landscape ? 2 : 3, 10, 20);
    }
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final minimum = (desktop ? 140.0 : 120.0) * (landscape ? 1.6 : 1.0);
    final gap = desktop ? 18.0 : 16.0;
    final columns = ((width + gap) / (minimum + gap)).floor().clamp(1, 99);
    return (columns, gap, desktop ? 22 : 20);
  }

  Widget _downloadedGrid(BuildContext context, _View view) => FadeSwitcher(
    scale: true,
    child: KeyedSubtree(
      key: ValueKey(view.downloaded.isEmpty),
      child: _downloadedBody(context, view),
    ),
  );

  Widget _downloadedBody(BuildContext context, _View view) {
    if (view.downloaded.isEmpty) {
      return StatusView(
        title: '没有下载完成的剧集',
        message: _missingHint(context),
        icon: Icons.download_done_rounded,
      );
    }
    final inset = AppScope.formFactorOf(context) == FormFactor.phone
        ? 16.0
        : 24.0;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth - inset * 2;
        final (columns, gap, runGap) = _grid(context, width);
        final tile = (width - gap * (columns - 1)) / columns;
        return GridView.builder(
          padding: EdgeInsets.fromLTRB(inset, 12, inset, 32),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: gap,
            mainAxisSpacing: runGap,
            mainAxisExtent: ProgressPoster.extentFor(
              context,
              tile,
              coverAspect: widget.store.coverCardAspect,
            ),
          ),
          itemCount: view.downloaded.length,
          itemBuilder: (context, index) {
            final item = view.downloaded[index];
            return Focus(
              key: ValueKey(item.drama.id),
              canRequestFocus: false,
              skipTraversal: true,
              onKeyEvent: (_, event) =>
                  wrapGridRow(index, columns, view.downloaded.length, event),
              child: ProgressPoster(
                drama: item.drama,
                width: tile,
                coverAspect: widget.store.coverCardAspect,
                progress: null,
                caption:
                    '${item.episodes.length} ${item.episodeUnit} · ${formatBytes(item.bytes)}',
                tag: zhContent(SourceSite.byId(item.drama.source).displayName),
                badge: item.pending > 0
                    ? zh('${item.pending} ${item.episodeUnit}下载中')
                    : null,
                selected: view.selection?.contains(item.drama.id),
                onTap: view.selection != null
                    ? () => _toggle(item.drama.id)
                    : () => openPage<void>(
                        context,
                        (_) => DownloadedDramaPage(
                          store: widget.store,
                          downloads: widget.downloads,
                          merges: widget.merges,
                          drama: item.drama,
                        ),
                      ),
                onMore: view.selection == null
                    ? () => setState(() => _selection = {item.drama.id})
                    : null,
              ),
            );
          },
        );
      },
    );
  }
}

class _JobRow extends StatelessWidget {
  const _JobRow({
    super.key,
    required this.job,
    required this.conversion,
    required this.selected,
    required this.busy,
    required this.onToggle,
    required this.onSelect,
    required this.onControl,
  });
  final DownloadJob job;
  final double? conversion;
  final bool? selected;
  final bool busy;
  final VoidCallback onToggle;
  final VoidCallback onSelect;
  final VoidCallback onControl;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final downloading = job.state == 'downloading';
    final failed = job.state == 'failed';
    final converted = (conversion ?? 0) > 0 ? conversion : null;
    final state = downloading
        ? '${(job.progress * 100).round()}%'
        : converted != null
        ? '${job.stateLabel} ${(converted * 100).round()}%'
        : job.stateLabel;
    final detail = switch (job.state) {
      'failed' => job.error,
      'queued' || 'converting' => '',
      _ when job.comic && job.pagesTotal > 0 =>
        '${job.pagesDone} / ${job.pagesTotal} 页 · ${formatBytes(job.bytes)}',
      _ when job.total > 0 =>
        '${formatBytes(job.bytes)} / ${formatBytes(job.total)}',
      _ when job.bytes > 0 => formatBytes(job.bytes),
      _ => '',
    };
    final secondary = TextStyle(fontSize: 12, color: colors.onSurfaceVariant);
    final title =
        '${job.drama.title} 第 ${job.episode.number} ${job.episodeUnit}';
    return Semantics(
      label: zh('$title，$state${detail.isEmpty ? '' : '，$detail'}'),
      checked: selected,
      child: FocusRing(
        radius: 16,
        child: GlassMaterial(
          color: colors.surfaceContainer,
          borderRadius: BorderRadius.circular(16),
          selected: selected == true,
          child: InkWell(
            onTap: selected == null ? null : onToggle,
            onLongPress: selected == null ? onSelect : null,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                spacing: 16,
                children: [
                  if (selected case final selected?)
                    Checkbox(value: selected, onChanged: (_) => onToggle()),
                  SizedBox(
                    width: 48,
                    height: 72,
                    child: DramaCover(
                      drama: job.drama,
                      radius: 8,
                      details: false,
                    ),
                  ),
                  Expanded(
                    child: ExcludeSemantics(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 6,
                        children: [
                          Row(
                            spacing: 8,
                            children: [
                              Flexible(
                                child: Text(
                                  zhContent(job.drama.title),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              Text(
                                zh('第 ${job.episode.number} ${job.episodeUnit}'),
                                style: TextStyle(
                                  fontSize: 14,
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                              SourceTag(job.drama.source),
                            ],
                          ),
                          LinearProgressIndicator(
                            value: job.converting ? converted : job.progress,
                            minHeight: 4,
                            borderRadius: BorderRadius.circular(2),
                            color: downloading || job.converting
                                ? null
                                : colors.outline,
                          ),
                          Row(
                            spacing: 12,
                            children: [
                              Text(
                                zh(state),
                                style: secondary.copyWith(
                                  fontWeight: FontWeight.w600,
                                  color: failed
                                      ? colors.error
                                      : downloading || job.converting
                                      ? colors.primary
                                      : null,
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  zh(detail),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: secondary,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (selected == null && !job.converting)
                    FocusRing(
                      radius: 20,
                      child: IconButton.filledTonal(
                        tooltip: failed
                            ? zh('重试')
                            : job.active
                            ? zh('暂停')
                            : zh('继续'),
                        onPressed: busy ? null : onControl,
                        icon: ToggleIconSwitcher(
                          child: Icon(
                            key: ValueKey((failed, job.active)),
                            failed
                                ? Icons.refresh_rounded
                                : job.active
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                          ),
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

String _remainingLabel(Duration remaining) {
  final seconds = remaining.inSeconds + 1;
  if (seconds < 60) return '约剩 $seconds 秒';
  final minutes = seconds ~/ 60;
  if (minutes < 60) return '约剩 $minutes 分 ${seconds % 60} 秒';
  return '约剩 ${minutes ~/ 60} 小时 ${minutes % 60} 分';
}

class _MergeRow extends StatelessWidget {
  const _MergeRow({super.key, required this.task, required this.onCancel});
  final MergeTask task;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final running = task.state == MergeState.running;
    final failed = task.state == MergeState.failed;
    final progress = task.progress;
    final state = switch (task.state) {
      MergeState.queued => '等待合并',
      MergeState.running when progress != null =>
        '${task.status} ${(progress * 100).floor()}%',
      MergeState.running => task.status,
      MergeState.done => '已完成',
      MergeState.failed => '失败',
      MergeState.cancelled => '已取消',
    };
    final detail = switch (task.state) {
      MergeState.running => switch (task.remaining) {
        final remaining? => _remainingLabel(remaining),
        null => '',
      },
      MergeState.queued => '${task.jobs.length} 集',
      _ => task.message,
    };
    final secondary = TextStyle(fontSize: 12, color: colors.onSurfaceVariant);
    return Semantics(
      label:
          '${task.fileName}，${zh(state)}${detail.isEmpty ? '' : '，${zh(detail)}'}',
      child: GlassMaterial(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            spacing: 16,
            children: [
              SizedBox(
                width: 48,
                height: 72,
                child: DramaCover(drama: task.drama, radius: 8, details: false),
              ),
              Expanded(
                child: ExcludeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 6,
                    children: [
                      Text(
                        task.fileName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      LinearProgressIndicator(
                        value: switch (task.state) {
                          MergeState.running => progress,
                          MergeState.done => 1,
                          _ => 0,
                        },
                        minHeight: 4,
                        borderRadius: BorderRadius.circular(2),
                        color: running ? null : colors.outline,
                      ),
                      Row(
                        spacing: 12,
                        children: [
                          Text(
                            zh(state),
                            style: secondary.copyWith(
                              fontWeight: FontWeight.w600,
                              color: failed
                                  ? colors.error
                                  : running
                                  ? colors.primary
                                  : null,
                            ),
                          ),
                          Expanded(
                            child: Text(
                              zh(detail),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: secondary,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              if (!task.finished)
                FocusRing(
                  radius: 20,
                  child: IconButton.filledTonal(
                    tooltip: zh('取消合并'),
                    onPressed: onCancel,
                    icon: const Icon(Icons.close_rounded),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

part of 'modules_page.dart';

class _ModuleDetails extends StatelessWidget {
  const _ModuleDetails({
    required this.module,
    required this.install,
    this.notes = const [],
  });
  final SourceModule module;
  final bool install;
  final List<Widget> notes;

  @override
  Widget build(BuildContext context) {
    final television = AppScope.of(context).television;
    final label = Theme.of(context).textTheme.labelLarge;
    final facts = _moduleFacts(module, install: install);
    final content = SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: television ? 4 : 0,
        children: [
          ...notes,
          if (module.description.isNotEmpty)
            television
                ? _FoldedText(zh(module.description), maxLines: 3)
                : Text(zh(module.description)),
          if (television)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Table(
                columnWidths: const {0: IntrinsicColumnWidth()},
                defaultVerticalAlignment: TableCellVerticalAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  for (final (title, body, lines) in facts)
                    TableRow(
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(right: 24, bottom: 12),
                          child: Text(title, style: label),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: _FoldedText(
                            body,
                            maxLines: lines,
                            list: body.contains('\n'),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            )
          else
            for (final (title, body, _) in facts) _ModuleFact(title, body),
        ],
      ),
    );
    return television ? SizedBox(width: 600, child: content) : content;
  }
}

class _FoldedText extends StatelessWidget {
  const _FoldedText(this.text, {required this.maxLines, this.list = false});
  final String text;
  final int maxLines;
  final bool list;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final items = list ? text.split('\n') : [text];
      final shown = items.first;
      final suffix = items.length > 1 ? ' +${items.length - 1}' : null;
      final painter = TextPainter(
        text: TextSpan(text: shown, style: DefaultTextStyle.of(context).style),
        maxLines: maxLines,
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout(maxWidth: constraints.maxWidth);
      final folded = suffix != null || painter.didExceedMaxLines;
      painter.dispose();
      final label = Text(
        shown,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
      );
      final content = suffix == null
          ? label
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(child: label),
                Text(suffix),
              ],
            );
      if (!folded) return content;
      return FocusRing(
        radius: 8,
        scale: 1,
        child: InkWell(
          focusColor: Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          onTap: () => showDialog<void>(
            context: context,
            builder: (_) => _FullTextDialog(text),
          ),
          child: content,
        ),
      );
    },
  );
}

class _FullTextDialog extends StatefulWidget {
  const _FullTextDialog(this.text);
  final String text;

  @override
  State<_FullTextDialog> createState() => _FullTextDialogState();
}

class _FullTextDialogState extends State<_FullTextDialog> {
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
    if (event is KeyUpEvent || step == null || !_scroll.hasClients) {
      return KeyEventResult.ignored;
    }
    final position = _scroll.position;
    _scroll.animateTo(
      (position.pixels + step).clamp(0, position.maxScrollExtent),
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOut,
    );
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    content: SizedBox(
      width: 600,
      child: Focus(
        autofocus: true,
        onKeyEvent: (_, event) => _onKey(event),
        child: SingleChildScrollView(
          controller: _scroll,
          child: Text(widget.text),
        ),
      ),
    ),
  );
}

class _ModuleDialog extends StatelessWidget {
  const _ModuleDialog({required this.module, required this.install});
  final SourceModule module;
  final bool install;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      zh(
        !install
            ? module.displayName
            : module.installed
            ? '更新 ${module.displayName}？'
            : '安装 ${module.displayName}？',
      ),
    ),
    content: _ModuleDetails(module: module, install: install),
    actions: [
      if (install) ...[
        FocusRing(
          radius: 20,
          child: TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context, false),
            child: Text(zh('取消')),
          ),
        ),
        FocusRing(
          radius: 20,
          child: FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(zh(module.installed ? '更新' : '安装')),
          ),
        ),
      ] else
        FocusRing(
          radius: 20,
          child: TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context),
            child: Text(zh('关闭')),
          ),
        ),
    ],
  );
}

class _ModuleMenu extends StatelessWidget {
  const _ModuleMenu({
    required this.module,
    required this.update,
    required this.enabled,
    required this.onToggle,
    required this.store,
    required this.onUpdate,
    required this.onUninstall,
    this.onLibrarySync,
  });
  final SourceModule module;
  final LocalStore store;
  final ModuleIndexEntry? update;
  final bool enabled;
  final ValueChanged<bool>? onToggle;
  final VoidCallback? onUpdate;
  final VoidCallback? onUninstall;
  final VoidCallback? onLibrarySync;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final toggle = onToggle;
    return AlertDialog(
      title: Text(zh(module.displayName)),
      content: _ModuleDetails(
        module: module,
        install: false,
        notes: [
          if (module.error.isNotEmpty)
            Text(
              zh(
                displayModuleError(
                  module.error,
                  loggedIn: store.syncState.paired,
                  adultUnlocked: store.syncState.adultUnlocked,
                ),
              ),
              style: TextStyle(color: colors.error),
            ),
          if (update case final update?)
            Text(
              zh('可更新到 ${update.version}'),
              style: TextStyle(color: colors.primary),
            ),
        ],
      ),
      actions: [
        ?_loginEntry(module, onSaved: onLibrarySync),
        if (module.browserFetch && WebViewBridge.supported)
          _BrowserVerifyButton(source: module.id),
        if (module.settings.isNotEmpty)
          ModuleSettingsButton(source: module.id, store: store),
        if (update != null)
          FocusRing(
            radius: 20,
            child: FilledButton.tonalIcon(
              onPressed: onUpdate,
              icon: const Icon(Icons.cloud_upload_outlined),
              label: Text(zh('更新')),
            ),
          ),
        // 內置模組唔出卸載掣，只可以停用。
        if (!module.bundled)
          FocusRing(
            radius: 20,
            child: FilledButton.tonalIcon(
              autofocus: toggle == null,
              onPressed: onUninstall,
              icon: const Icon(Icons.delete_outline_rounded),
              label: Text(zh('卸载')),
            ),
          ),
        FocusRing(
          radius: 20,
          child: FilledButton.tonalIcon(
            autofocus: true,
            onPressed: toggle == null ? null : () => toggle(!enabled),
            icon: Icon(
              enabled
                  ? Icons.block_rounded
                  : Icons.check_circle_outline_rounded,
            ),
            label: Text(zh(enabled ? '禁用' : '启用')),
          ),
        ),
      ],
    );
  }
}

class _AddressDialog extends StatefulWidget {
  const _AddressDialog();

  @override
  State<_AddressDialog> createState() => _AddressDialogState();
}

class _AddressDialogState extends State<_AddressDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() => Navigator.pop(context, _controller.text.trim());

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(zh('导入源地址')),
    content: SizedBox(
      width: double.maxFinite,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          Text(
            zh('粘贴模块 zip 下载地址，每行一个，可一次批量导入多个。'),
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          FormTextField(
            controller: _controller,
            autofocus: true,
            url: true,
            minLines: 3,
            maxLines: 8,
            decoration: const InputDecoration(
              hintText: 'https://…/module.zip\nhttps://…/another.zip',
              border: OutlineInputBorder(),
            ),
          ),
        ],
      ),
    ),
    actions: [
      FocusRing(
        radius: 20,
        child: TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(zh('取消')),
        ),
      ),
      FocusRing(
        radius: 20,
        child: FilledButton(onPressed: _submit, child: Text(zh('导入'))),
      ),
    ],
  );
}

enum _AddressInstallStatus { pending, running, succeeded, failed, cancelled }

/// 批量导入源地址的进度对话框：逐个下载安装（installOne 由
/// 调用方提供，行返单地址安装路径），逐项显示等待／导入中／
/// 成功（模块名）／失败（错误）。点取消会完成当前一个再停，
/// 其余标已取消；完结出成功／失败汇总。
class _BatchAddressInstallDialog extends StatefulWidget {
  const _BatchAddressInstallDialog({
    required this.addresses,
    required this.installOne,
  });
  final List<String> addresses;

  /// 安装单个地址，成功回传结果文案（如「X 已安装」），
  /// 失败抛错。
  final Future<String> Function(String address) installOne;

  @override
  State<_BatchAddressInstallDialog> createState() =>
      _BatchAddressInstallDialogState();
}

class _BatchAddressInstallDialogState
    extends State<_BatchAddressInstallDialog> {
  late final _statuses = List.filled(
    widget.addresses.length,
    _AddressInstallStatus.pending,
  );
  late final _results = List<String?>.filled(widget.addresses.length, null);
  var _cancelled = false;
  var _done = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _run());
  }

  Future<void> _run() async {
    for (var i = 0; i < widget.addresses.length; i++) {
      if (_cancelled) break;
      if (!mounted) return;
      setState(() => _statuses[i] = _AddressInstallStatus.running);
      try {
        final result = await widget.installOne(widget.addresses[i]);
        if (!mounted) return;
        setState(() {
          _statuses[i] = _AddressInstallStatus.succeeded;
          _results[i] = result;
        });
      } catch (failure) {
        if (!mounted) return;
        setState(() {
          _statuses[i] = _AddressInstallStatus.failed;
          _results[i] = '$failure';
        });
      }
    }
    if (!mounted) return;
    setState(() {
      for (var i = 0; i < _statuses.length; i++) {
        if (_statuses[i] == _AddressInstallStatus.pending) {
          _statuses[i] = _AddressInstallStatus.cancelled;
        }
      }
      _done = true;
    });
  }

  int _count(_AddressInstallStatus status) =>
      _statuses.where((value) => value == status).length;

  Widget _statusIcon(_AddressInstallStatus status, ColorScheme colors) =>
      switch (status) {
        _AddressInstallStatus.pending => Icon(
          Icons.schedule_rounded,
          color: colors.onSurfaceVariant,
        ),
        _AddressInstallStatus.running => const SizedBox.square(
          dimension: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
        _AddressInstallStatus.succeeded => Icon(
          Icons.check_circle_rounded,
          color: colors.primary,
        ),
        _AddressInstallStatus.failed => Icon(
          Icons.error_rounded,
          color: colors.error,
        ),
        _AddressInstallStatus.cancelled => Icon(
          Icons.cancel_rounded,
          color: colors.onSurfaceVariant,
        ),
      };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final total = widget.addresses.length;
    final finished =
        _count(_AddressInstallStatus.succeeded) +
        _count(_AddressInstallStatus.failed);
    return PopScope(
      canPop: _done,
      child: AlertDialog(
        title: Text(zh(_done ? '导入完成' : '正在导入源')),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 12,
              children: [
                Text(zh('已完成 $finished/$total')),
                LinearProgressIndicator(
                  value: total == 0 ? null : finished / total,
                ),
                for (var i = 0; i < total; i++)
                  Row(
                    spacing: 10,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: _statusIcon(_statuses[i], colors),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.addresses[i],
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (_results[i] case final result?)
                              Text(
                                result,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color:
                                      _statuses[i] ==
                                          _AddressInstallStatus.failed
                                      ? colors.error
                                      : colors.onSurfaceVariant,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                if (_done) ...[
                  const Divider(height: 1),
                  Text(
                    zh(
                      '成功 ${_count(_AddressInstallStatus.succeeded)} · '
                      '失败 ${_count(_AddressInstallStatus.failed)}'
                      '${_count(_AddressInstallStatus.cancelled) > 0 ? ' · 已取消 ${_count(_AddressInstallStatus.cancelled)}' : ''}',
                    ),
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          if (_done)
            FocusRing(
              radius: 20,
              child: FilledButton(
                autofocus: true,
                onPressed: () => Navigator.pop(context),
                child: Text(zh('完成')),
              ),
            )
          else
            FocusRing(
              radius: 20,
              child: TextButton(
                onPressed: _cancelled
                    ? null
                    : () => setState(() => _cancelled = true),
                child: Text(zh(_cancelled ? '取消中…' : '取消')),
              ),
            ),
        ],
      ),
    );
  }
}

class _Loading extends StatelessWidget {
  const _Loading();

  @override
  Widget build(BuildContext context) => const SkeletonList();
}

class _Note extends StatelessWidget {
  const _Note(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Text(
      zh(text),
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        height: 1.6,
      ),
    ),
  );
}

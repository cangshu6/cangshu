import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../../novel/legado_engine.dart';
import '../../novel/local_book.dart';
import '../../novel/novel_models.dart';
import '../../novel/novel_store.dart';
import '../../zh_script.dart';
import '../widgets/glass.dart';
import 'novel_book_reader_page.dart';

/// 仓鼠小说五页（书架/发现/搜索/书源/设置）+ 书籍详情页。
/// 数据与引擎走 lib/novel/ 契约：NovelStore（ChangeNotifier）、
/// LegadoEngine、本地书 parseTxt/parseEpub；阅读器
/// NovelBookReaderPage 自己拉目录/本地章节，这里只传 store+book。
/// 中文 UI 字符串包 zh()，书名/作者/简介等内容包 zhContent()。

const _bottomPad = 96.0;

void _toast(BuildContext context, String message) {
  if (!context.mounted) return;
  // maybeOf：context 不在 Scaffold 下时 of() 直接抛异常闪退。
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
    SnackBar(content: Text(zh(message)), behavior: SnackBarBehavior.floating),
  );
}

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
  return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
}

/// 超长文本只截断展示：源站返回 MB 级简介/正文快照时，
/// SelectableText/Text 整段排版会卡死甚至被系统杀掉。
String _capText(String text, [int max = 20000]) =>
    text.length > max ? '${text.substring(0, max)}…' : text;

/// 去重保序：同名书源/同名书会让 DropdownButton 断言闪退
/// （value 对应多条 item）。
List<String> _uniqueNames(Iterable<String> names) {
  final seen = <String>{};
  return [
    for (final name in names)
      if (name.isNotEmpty && seen.add(name)) name,
  ];
}

/// 本地书元数据在后台 isolate 解析（顶层函数供 compute 用）：
/// 大 TXT/EPUB 在 UI 线程同步分章会 ANR/闪退；只回传
/// (标题, 章节数, 末章标题)，不把整本正文拷回主 isolate。
(String, int, String) _localBookMeta((bool, List<int>, String) args) {
  final (isEpub, bytes, baseName) = args;
  if (isEpub) {
    final parsed = parseEpub(bytes);
    return (
      parsed.$1.trim().isEmpty ? baseName : parsed.$1.trim(),
      parsed.$2.length,
      parsed.$2.isEmpty ? '' : parsed.$2.last.title,
    );
  }
  final chapters = parseTxt(bytes);
  return (
    baseName,
    chapters.length,
    chapters.isEmpty ? '' : chapters.last.title,
  );
}

/// 每页页头：左上小仓鼠图标（只作标识，不可点；书架系统返回键
/// 回大厅，其他页返回键回书架）+ 标题 + 右侧操作。
class NovelPageHeader extends StatelessWidget {
  const NovelPageHeader({
    super.key,
    required this.title,
    required this.onBackToLobby,
    this.actions = const [],
  });

  final String title;

  /// 保留参数兼容五页调用；页头仓鼠已不可点，不再触发。
  final VoidCallback onBackToLobby;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Image.asset(
              'assets/cangshu-icon-1024.png',
              width: 36,
              height: 36,
              fit: BoxFit.cover,
              // 1024 原图按显示尺寸解码，五页页头各一份不占内存。
              cacheWidth: 108,
              cacheHeight: 108,
              errorBuilder: (context, error, stackTrace) => const SizedBox(
                width: 36,
                height: 36,
                child: Icon(Icons.menu_book_rounded, size: 22),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              zh(title),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.3,
              ),
            ),
          ),
          if (actions.isNotEmpty)
            Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 6,
              children: actions,
            ),
        ],
      ),
    );
  }
}

/// 书封面：网络图，失败/无图时深蓝占位卡（书名+作者）。
class NovelCover extends StatelessWidget {
  const NovelCover({
    super.key,
    required this.book,
    this.width = 54,
    this.height = 72,
    this.radius = 8,
    this.showTitleOnPlaceholder = true,
  });

  final NovelBook book;
  final double width;
  final double height;
  final double radius;
  final bool showTitleOnPlaceholder;

  Widget _placeholder(BuildContext context) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF1D3557), Color(0xFF2A4A73)],
        ),
      ),
      padding: const EdgeInsets.all(6),
      child: showTitleOnPlaceholder
          ? Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  zhContent(book.name),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: width >= 90 ? 15 : 11,
                    fontWeight: FontWeight.w700,
                    height: 1.25,
                  ),
                ),
                if (book.author.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    zhContent(book.author),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.75),
                      fontSize: width >= 90 ? 12 : 9,
                    ),
                  ),
                ],
              ],
            )
          : const Icon(Icons.menu_book_rounded, color: Colors.white70),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cover = book.cover.trim();
    final uri = Uri.tryParse(cover);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return _placeholder(context);
    }
    // 按显示尺寸×像素比解码：此前全尺寸解码（封面常上千像素），
    // 图片缓存被大图挤爆，切回书架封面反复重下/重解码闪烁。
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Image.network(
        cover,
        width: width,
        height: height,
        fit: BoxFit.cover,
        // clamp：cacheWidth<=0 触发断言，异常 dpr 下也不全尺寸解码。
        cacheWidth: (width * dpr).round().clamp(1, 1024),
        cacheHeight: (height * dpr).round().clamp(1, 1024),
        // 重建/切回时保留旧图，不闪占位卡。
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
        headers: const {
          'User-Agent':
              'Mozilla/5.0 (Linux; Android 13; Mobile) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36',
        },
        errorBuilder: (context, error, stackTrace) => _placeholder(context),
        loadingBuilder: (context, child, progress) =>
            progress == null ? child : _placeholder(context),
      ),
    );
  }
}

/// 连点防重：同一本书 600ms 内重复 push 会叠两层阅读器/详情页，
/// 返回时像闪退/退不干净。
final _lastOpenAt = <String, int>{};
bool _openOnce(String key) {
  final now = DateTime.now().millisecondsSinceEpoch;
  if (now - (_lastOpenAt[key] ?? 0) < 600) return false;
  _lastOpenAt[key] = now;
  return true;
}

void _openReader(BuildContext context, NovelStore store, NovelBook book) {
  if (!context.mounted || !_openOnce('reader:${book.id}')) return;
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => NovelBookReaderPage(store: store, book: book),
    ),
  );
}

void _openDetail(BuildContext context, NovelStore store, NovelBook book) {
  if (!context.mounted || !_openOnce('detail:${book.id}')) return;
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => NovelBookDetailPage(store: store, book: book),
    ),
  );
}

Widget _emptyState(
  BuildContext context, {
  required IconData icon,
  required String title,
  required String message,
  List<Widget> actions = const [],
}) {
  final theme = Theme.of(context);
  return Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(28, 28, 28, _bottomPad),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 56, color: theme.colorScheme.primary),
          const SizedBox(height: 20),
          Text(
            zh(title),
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          Text(
            zh(message),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 24),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              alignment: WrapAlignment.center,
              children: actions,
            ),
          ],
        ],
      ),
    ),
  );
}

/// 输入对话框（新建分组/粘贴导入/链接导入等共用）。
Future<String?> _inputDialog(
  BuildContext context, {
  required String title,
  required String hint,
  String confirmLabel = '确定',
  int maxLines = 1,
  String initial = '',
}) {
  if (!context.mounted) return Future<String?>.value();
  return showDialog<String>(
    context: context,
    builder: (context) => _InputDialog(
      title: title,
      hint: hint,
      confirmLabel: confirmLabel,
      maxLines: maxLines,
      initial: initial,
    ),
  );
}

/// controller 归对话框 State 所有并随其 dispose 释放：
/// 此前每次弹窗泄漏一个 TextEditingController，且在
/// showDialog 返回后立即 dispose 会撞退出动画里的 TextField。
class _InputDialog extends StatefulWidget {
  const _InputDialog({
    required this.title,
    required this.hint,
    required this.confirmLabel,
    required this.maxLines,
    required this.initial,
  });

  final String title;
  final String hint;
  final String confirmLabel;
  final int maxLines;
  final String initial;

  @override
  State<_InputDialog> createState() => _InputDialogState();
}

class _InputDialogState extends State<_InputDialog> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(zh(widget.title)),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLines: widget.maxLines,
        decoration: InputDecoration(hintText: zh(widget.hint)),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(zh('取消')),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: Text(zh(widget.confirmLabel)),
        ),
      ],
    );
  }
}

Future<bool> _confirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = '确定',
}) async {
  if (!context.mounted) return false;
  final result = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(zh(title)),
      content: Text(zh(message)),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(zh('取消')),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(zh(confirmLabel)),
        ),
      ],
    ),
  );
  return result ?? false;
}

// ---------------------------------------------------------------- 书架

class NovelShelfPage extends StatefulWidget {
  const NovelShelfPage({
    super.key,
    required this.store,
    required this.onBackToLobby,
    required this.onGoSearch,
    required this.onGoDiscover,
  });

  final NovelStore store;
  final VoidCallback onBackToLobby;
  final VoidCallback onGoSearch;
  final VoidCallback onGoDiscover;

  @override
  State<NovelShelfPage> createState() => _NovelShelfPageState();
}

class _NovelShelfPageState extends State<NovelShelfPage> {
  /// '' = 全部，'__none__' = 未分组，其余为分组名。
  var _groupFilter = '';

  /// 本次会话新建但还没有书的分组（有书后以书架数据为准）。
  final _extraGroups = <String>{};

  NovelStore get store => widget.store;

  List<String> get _groups {
    final groups = <String>{..._extraGroups};
    for (final book in store.shelf) {
      final group = book.group.trim();
      if (group.isNotEmpty && group != '未分组') groups.add(group);
    }
    return groups.toList()..sort();
  }

  List<NovelBook> get _visible {
    if (_groupFilter.isEmpty) return store.shelf;
    if (_groupFilter == '__none__') {
      return store.shelf
          .where(
            (book) =>
                book.group.trim().isEmpty || book.group.trim() == '未分组',
          )
          .toList();
    }
    return store.shelf
        .where((book) => book.group.trim() == _groupFilter)
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final books = _visible;
        return SafeArea(
          bottom: false,
          child: Column(
            children: [
              NovelPageHeader(
                title: '书架 (${store.shelf.length})',
                onBackToLobby: widget.onBackToLobby,
                actions: [
                  IconButton(
                    tooltip: zh('导入本地书'),
                    icon: const Icon(Icons.file_upload_outlined),
                    onPressed: _importLocalBooks,
                  ),
                  IconButton(
                    tooltip: zh('搜索'),
                    icon: const Icon(Icons.search_rounded),
                    onPressed: widget.onGoSearch,
                  ),
                ],
              ),
              if (store.shelf.isNotEmpty) _groupChips(context),
              Expanded(
                child: store.shelf.isEmpty
                    ? _emptyState(
                        context,
                        icon: Icons.bookmarks_outlined,
                        title: '还没有书',
                        message: '去发现里找书，或导入本地 txt / epub 书籍。',
                        actions: [
                          FilledButton.tonal(
                            onPressed: widget.onGoDiscover,
                            child: Text(zh('去发现')),
                          ),
                          FilledButton.tonal(
                            onPressed: _importLocalBooks,
                            child: Text(zh('导入本地书')),
                          ),
                        ],
                      )
                    : books.isEmpty
                    ? _emptyState(
                        context,
                        icon: Icons.folder_open_outlined,
                        title: '这个分组还没有书',
                        message: '长按书架里的书可以改分组。',
                      )
                    : GridView.builder(
                        padding: const EdgeInsets.fromLTRB(
                          16,
                          8,
                          16,
                          _bottomPad,
                        ),
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 2,
                              crossAxisSpacing: 14,
                              mainAxisSpacing: 14,
                              mainAxisExtent: 232,
                            ),
                        itemCount: books.length,
                        itemBuilder: (context, index) =>
                            _bookCard(context, books[index]),
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _groupChips(BuildContext context) {
    Widget chip(String label, String value) => GlassChip(
      label: label,
      selected: _groupFilter == value,
      onTap: () => setState(() => _groupFilter = value),
    );
    final groups = _groups;
    // builder 懒构建：分组多时 children 全量建 chip 每次 notify 都卡。
    return SizedBox(
      height: 44,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
        itemCount: groups.length + 3,
        itemBuilder: (context, index) {
          final Widget item;
          if (index == 0) {
            item = chip('全部', '');
          } else if (index == 1) {
            item = chip('未分组', '__none__');
          } else if (index == groups.length + 2) {
            item = GlassChip(
              label: '+ 新建分组',
              selected: false,
              onTap: _createGroup,
            );
          } else {
            final group = groups[index - 2];
            item = chip(group, group);
          }
          return Padding(
            padding: EdgeInsets.only(left: index == 0 ? 0 : 8),
            child: item,
          );
        },
      ),
    );
  }

  Future<void> _createGroup() async {
    final name = await _inputDialog(
      context,
      title: '新建分组',
      hint: '分组名称',
      confirmLabel: '创建',
    );
    if (name == null || name.trim().isEmpty || !mounted) return;
    setState(() {
      _extraGroups.add(name.trim());
      _groupFilter = name.trim();
    });
  }

  Widget _bookCard(BuildContext context, NovelBook book) {
    final theme = Theme.of(context);
    final total = book.knownChapterCount;
    final progress = total > 0
        ? (book.chapterIndex / total).clamp(0.0, 1.0)
        : 0.0;
    final percent = (progress * 100).round();
    final current = book.lastReadTitle.isNotEmpty
        ? book.lastReadTitle
        : (book.chapterIndex > 0 ? '第 ${book.chapterIndex + 1} 章' : '未开始');
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openReader(context, store, book),
        onLongPress: () => _bookMenu(context, book),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Stack(
                children: [
                  NovelCover(book: book, width: 84, height: 112, radius: 10),
                  if (book.hasUpdate)
                    Positioned(
                      top: 0,
                      right: 0,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.error,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          zh('有更新'),
                          style: TextStyle(
                            color: theme.colorScheme.onError,
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                zhContent(book.name),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                zhContent(current),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              Row(
                children: [
                  Expanded(
                    child: LinearProgressIndicator(
                      value: progress,
                      minHeight: 4,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '$percent%',
                    style: TextStyle(
                      fontSize: 11,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _bookMenu(BuildContext context, NovelBook book) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                zhContent(book.name),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: book.author.isEmpty
                  ? null
                  : Text(zhContent(book.author)),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.info_outline_rounded),
              title: Text(zh('详情')),
              onTap: () => Navigator.of(context).pop('detail'),
            ),
            ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: Text(zh('改分组')),
              onTap: () => Navigator.of(context).pop('group'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded),
              title: Text(zh('删除')),
              onTap: () => Navigator.of(context).pop('delete'),
            ),
          ],
        ),
      ),
    );
    if (action == null || !context.mounted) return;
    if (action == 'detail') {
      _openDetail(context, store, book);
    } else if (action == 'group') {
      await _changeGroup(context, book);
    } else if (action == 'delete') {
      final confirmed = await _confirmDialog(
        context,
        title: '删除这本书？',
        message: book.localType.isEmpty
            ? '将从书架移除，阅读进度一并清除。'
            : '将从书架移除，本地书籍文件一并删除。',
        confirmLabel: '删除',
      );
      if (!confirmed || !context.mounted) return;
      store.removeFromShelf(book.id);
      if (book.localPath.isNotEmpty) {
        try {
          await File(book.localPath).delete();
        } catch (_) {}
      }
      if (context.mounted) _toast(context, '已删除');
    }
  }

  Future<void> _changeGroup(BuildContext context, NovelBook book) async {
    final groups = _groups;
    final picked = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(zh('改分组')),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.of(context).pop('未分组'),
            child: Text(zh('未分组')),
          ),
          for (final group in groups)
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(group),
              child: Text(zhContent(group)),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.of(context).pop('__new__'),
            child: Text(zh('+ 新建分组')),
          ),
        ],
      ),
    );
    if (picked == null || !context.mounted) return;
    var group = picked;
    if (picked == '__new__') {
      final name = await _inputDialog(
        context,
        title: '新建分组',
        hint: '分组名称',
        confirmLabel: '创建',
      );
      if (name == null || name.trim().isEmpty || !context.mounted) return;
      group = name.trim();
      _extraGroups.add(group);
    }
    store.updateBook(book.copyWith(group: group));
    if (context.mounted) _toast(context, '已移动到分组');
  }

  /// 导入本地书：多选 txt/epub，复制到 novel/books/，
  /// 解析取标题与章节数后入架。
  Future<void> _importLocalBooks() async {
    final List<PlatformFile> files;
    try {
      files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['txt', 'epub'],
      );
    } catch (error) {
      // 选择器本身抛错（权限/插件）此前是未捕获异步异常。
      if (mounted) _toast(context, '导入失败：$error');
      return;
    }
    if (files.isEmpty || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    var added = 0;
    var failed = 0;
    try {
      final booksDir = store.booksDir;
      await booksDir.create(recursive: true);
      for (var i = 0; i < files.length; i++) {
        final file = files[i];
        try {
          // 超大文件整读+解析必 OOM/ANR，先按大小拦下计失败。
          if (((await file.length()) ?? 0) > 64 * 1024 * 1024) {
            failed++;
            continue;
          }
          final bytes = file.path != null
              ? await File(file.path!).readAsBytes()
              : await file.readAsBytes();
          final lower = file.name.toLowerCase();
          final isEpub = lower.endsWith('.epub');
          final ext = isEpub ? 'epub' : 'txt';
          final baseName = file.name.replaceAll(
            RegExp(r'\.(txt|epub)$', caseSensitive: false),
            '',
          );
          // 后台 isolate 解析，不堵 UI 线程（见 _localBookMeta）。
          final (title, chapterCount, lastChapter) = await compute(
            _localBookMeta,
            (isEpub, bytes, baseName),
          );
          final stamp = DateTime.now().millisecondsSinceEpoch;
          final safeName = file.name.replaceAll(RegExp(r'[/\\]'), '_');
          final dest = File('${booksDir.path}/$stamp-$i-$safeName');
          await dest.writeAsBytes(bytes, flush: true);
          final group = (_groupFilter.isEmpty || _groupFilter == '__none__')
              ? '未分组'
              : _groupFilter;
          store.addToShelf(
            NovelBook(
              id: NovelBook.makeId(localPath: dest.path),
              name: title,
              sourceName: '本地',
              intro: '本地书籍，共 $chapterCount 章',
              lastChapter: lastChapter,
              group: group,
              localPath: dest.path,
              localType: ext,
              knownChapterCount: chapterCount,
            ),
          );
          added++;
        } catch (_) {
          failed++;
        }
      }
    } catch (_) {
      failed += files.length - added;
    }
    if (!mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          zh(
            failed == 0
                ? '已导入 $added 本本地书'
                : '已导入 $added 本，$failed 本失败',
          ),
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}

// ---------------------------------------------------------------- 发现

class NovelDiscoverPage extends StatefulWidget {
  const NovelDiscoverPage({
    super.key,
    required this.store,
    required this.onBackToLobby,
    required this.onGoSources,
  });

  final NovelStore store;
  final VoidCallback onBackToLobby;
  final VoidCallback onGoSources;

  @override
  State<NovelDiscoverPage> createState() => _NovelDiscoverPageState();
}

class _NovelDiscoverPageState extends State<NovelDiscoverPage> {
  late final LegadoEngine _engine = LegadoEngine(widget.store);
  String? _sourceId;
  String? _categoryUrl;
  var _page = 1;
  var _books = <NovelBook>[];
  var _loading = false;
  var _loadingMore = false;
  String? _error;

  /// 加载代次：切源/切分类后旧请求回来直接丢弃，
  /// 不能覆盖新分类的书单或把 loading 状态写乱。
  var _loadSeq = 0;

  /// 已加载/正在加载的「源|分类」键，避免 build 里重复触发。
  String? _loadedKey;

  /// @js: exploreUrl 的分类要执行 JS 才拿得到，按源缓存。
  final _jsCategories = <String, List<(String, String)>>{};
  final _jsCategoriesLoading = <String>{};
  String? _categoriesError;

  NovelStore get store => widget.store;

  List<BookSource> get _sources => store.sources
      .where((source) => source.enabled && source.enabledExplore)
      .toList();

  BookSource? get _source {
    final sources = _sources;
    if (sources.isEmpty) return null;
    for (final source in sources) {
      if (source.id == _sourceId) return source;
    }
    return sources.first;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final source = _source;
        return SafeArea(
          bottom: false,
          child: Column(
            children: [
              NovelPageHeader(
                title: '发现',
                onBackToLobby: widget.onBackToLobby,
              ),
              if (source == null)
                Expanded(
                  child: _emptyState(
                    context,
                    icon: Icons.explore_off_outlined,
                    title: '还没有书源',
                    message: '导入 Legado 书源并启用发现后，这里就能浏览书单了。',
                    actions: [
                      FilledButton.tonal(
                        onPressed: widget.onGoSources,
                        child: Text(zh('去书源页导入')),
                      ),
                    ],
                  ),
                )
              else
                Expanded(child: _discoverBody(context, source)),
            ],
          ),
        );
      },
    );
  }

  Widget _discoverBody(BuildContext context, BookSource source) {
    // build 里同步解析分类：畸形 exploreUrl 抛错不能带崩整页。
    var categories = const <(String, String)>[];
    try {
      categories = _engine.exploreCategories(source);
    } catch (error) {
      _categoriesError = '$error';
    }
    final exploreText = source.exploreUrl.trim();
    if (categories.isEmpty &&
        (exploreText.startsWith('@js:') || exploreText.startsWith('<js>'))) {
      categories = _jsCategories[source.id] ?? const [];
      if (!_jsCategories.containsKey(source.id) &&
          !_jsCategoriesLoading.contains(source.id)) {
        _jsCategoriesLoading.add(source.id);
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          try {
            final loaded = await _engine.exploreCategoriesAsync(source);
            if (mounted) {
              setState(() => _jsCategories[source.id] = loaded);
            }
          } catch (error) {
            if (mounted) {
              setState(() {
                _jsCategories[source.id] = const [];
                _categoriesError = '$error';
              });
            }
          } finally {
            _jsCategoriesLoading.remove(source.id);
          }
        });
      }
    }
    final categoryUrl = categories.any((c) => c.$2 == _categoryUrl)
        ? _categoryUrl
        : (categories.isEmpty ? null : categories.first.$2);
    final key = '${source.id}|${categoryUrl ?? ''}';
    if (_loadedKey != key && categoryUrl != null) {
      _loadedKey = key;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load(source, categoryUrl, reset: true);
      });
    }
    return Column(
      children: [
        // builder 懒构建：书源/分类上百时 children 全量建 chip，
        // 每次 store notify 重建都卡顿甚至 ANR。
        SizedBox(
          height: 44,
          child: Builder(
            builder: (context) {
              final items = _sources;
              return ListView.builder(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                itemCount: items.length,
                itemBuilder: (context, index) {
                  final item = items[index];
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: GlassChip(
                      label: item.name,
                      selected: item.id == source.id,
                      onTap: () => setState(() {
                        _sourceId = item.id;
                        _categoryUrl = null;
                      }),
                    ),
                  );
                },
              );
            },
          ),
        ),
        if (categories.isNotEmpty)
          SizedBox(
            height: 44,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
              itemCount: categories.length,
              itemBuilder: (context, index) {
                final category = categories[index];
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: GlassChip(
                    label: category.$1,
                    selected: category.$2 == categoryUrl,
                    onTap: () => setState(() => _categoryUrl = category.$2),
                  ),
                );
              },
            ),
          ),
        Expanded(child: _bookList(context, source, categoryUrl)),
      ],
    );
  }

  Widget _bookList(
    BuildContext context,
    BookSource source,
    String? categoryUrl,
  ) {
    if (categoryUrl == null) {
      if (_jsCategoriesLoading.contains(source.id)) {
        return const Center(child: CircularProgressIndicator());
      }
      return _emptyState(
        context,
        icon: Icons.category_outlined,
        title: '这个书源没有发现分类',
        message: _categoriesError == null
            ? '换一个书源试试，或去搜索页搜书。'
            : '分类生成失败：${_shortError(_categoriesError!)}',
      );
    }
    if (_loading && _books.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _books.isEmpty) {
      return _emptyState(
        context,
        icon: Icons.cloud_off_outlined,
        title: '加载失败',
        message: _shortError(_error!),
        actions: [
          FilledButton.tonal(
            onPressed: () => _load(source, categoryUrl, reset: true),
            child: Text(zh('重试')),
          ),
        ],
      );
    }
    if (_books.isEmpty) {
      return _emptyState(
        context,
        icon: Icons.menu_book_outlined,
        title: '这里暂时没有书',
        message: '下拉刷新或换个分类试试。',
      );
    }
    return RefreshIndicator(
      onRefresh: () => _load(source, categoryUrl, reset: true),
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 4, 16, _bottomPad),
        itemCount: _books.length + 1,
        itemBuilder: (context, index) {
          if (index == _books.length) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: _loadingMore
                    ? const CircularProgressIndicator()
                    : OutlinedButton(
                        onPressed: () =>
                            _load(source, categoryUrl, reset: false),
                        child: Text(zh('加载更多')),
                      ),
              ),
            );
          }
          // 书单被新请求替换缩短时旧 index 不能越界闪退。
          if (index < 0 || index >= _books.length) {
            return const SizedBox.shrink();
          }
          return _rankTile(context, _books[index], index);
        },
      ),
    );
  }

  Widget _rankTile(BuildContext context, NovelBook book, int index) {
    final theme = Theme.of(context);
    final rankColor = switch (index) {
      0 => const Color(0xFFE8A13A),
      1 => const Color(0xFF9AA5B1),
      2 => const Color(0xFFC47B4A),
      _ => theme.colorScheme.surfaceContainerHighest,
    };
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: () => _openDetail(context, store, book),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Stack(
                children: [
                  NovelCover(book: book, width: 60, height: 80),
                  Positioned(
                    top: 0,
                    left: 0,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: rankColor,
                        borderRadius: const BorderRadius.only(
                          topLeft: Radius.circular(8),
                          bottomRight: Radius.circular(8),
                        ),
                      ),
                      child: Text(
                        '${index + 1}',
                        style: TextStyle(
                          color: index < 3
                              ? Colors.white
                              : theme.colorScheme.onSurfaceVariant,
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      zhContent(book.name),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (book.author.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        zhContent(book.author),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (book.intro.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        zhContent(book.intro),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.4,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 错误信息截断：整串 URL 报错会把屏幕刷满，看不出重点。
  static String _shortError(String error) =>
      error.length > 300 ? '${error.substring(0, 300)}…' : error;

  Future<void> _load(
    BookSource source,
    String categoryUrl, {
    required bool reset,
  }) async {
    if (!mounted) return;
    final int seq;
    if (reset) {
      // 切源/分类时旧请求还在飞也不能挡住新请求（此前直接 return，
      // 新分类永远不加载、旧结果还覆盖进来）；新代次让旧结果作废。
      seq = ++_loadSeq;
      setState(() {
        _loading = true;
        _loadingMore = false;
        _error = null;
        _page = 1;
      });
    } else {
      if (_loadingMore || _loading) return;
      seq = _loadSeq;
      setState(() => _loadingMore = true);
    }
    final page = reset ? 1 : _page + 1;
    try {
      final books = await _engine.explore(source, categoryUrl, page);
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        if (reset) {
          _books = books;
        } else {
          _books = [..._books, ...books];
        }
        _page = page;
        _loading = false;
        _loadingMore = false;
        _error = null;
      });
      if (!reset && books.isEmpty) _toast(context, '没有更多了');
    } catch (error) {
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        _error = '$error';
      });
      if (!reset) _toast(context, '加载失败：$error');
    }
  }
}

// ---------------------------------------------------------------- 搜索

class NovelSearchPage extends StatefulWidget {
  const NovelSearchPage({
    super.key,
    required this.store,
    required this.onBackToLobby,
    required this.onGoSources,
  });

  final NovelStore store;
  final VoidCallback onBackToLobby;
  final VoidCallback onGoSources;

  @override
  State<NovelSearchPage> createState() => _NovelSearchPageState();
}

class _NovelSearchPageState extends State<NovelSearchPage> {
  late final LegadoEngine _engine = LegadoEngine(widget.store);
  final _controller = TextEditingController();
  var _results = <NovelBook>[];
  var _searching = false;
  var _searched = false;
  String? _error;

  NovelStore get store => widget.store;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final hasSources = store.sources.any((source) => source.enabled);
        return SafeArea(
          bottom: false,
          child: Column(
            children: [
              NovelPageHeader(
                title: '搜索',
                onBackToLobby: widget.onBackToLobby,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _controller,
                        textInputAction: TextInputAction.search,
                        decoration: InputDecoration(
                          hintText: zh('输入书名或作者'),
                          prefixIcon: const Icon(Icons.search_rounded),
                          isDense: true,
                        ),
                        onSubmitted: (_) => _search(),
                      ),
                    ),
                    const SizedBox(width: 10),
                    FilledButton(
                      onPressed: _searching ? null : _search,
                      child: Text(zh('搜索')),
                    ),
                  ],
                ),
              ),
              Expanded(child: _body(context, hasSources)),
            ],
          ),
        );
      },
    );
  }

  Widget _body(BuildContext context, bool hasSources) {
    if (!hasSources) {
      return _emptyState(
        context,
        icon: Icons.source_outlined,
        title: '还没有书源',
        message: '导入并启用 Legado 书源后，就能多源聚合搜书了。',
        actions: [
          FilledButton.tonal(
            onPressed: widget.onGoSources,
            child: Text(zh('去书源页导入')),
          ),
        ],
      );
    }
    if (_searching) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return _emptyState(
        context,
        icon: Icons.cloud_off_outlined,
        title: '搜索失败',
        message: _NovelDiscoverPageState._shortError(_error!),
        actions: [
          FilledButton.tonal(
            onPressed: _search,
            child: Text(zh('重试')),
          ),
        ],
      );
    }
    if (!_searched) {
      return _emptyState(
        context,
        icon: Icons.search_rounded,
        title: '搜一本书',
        message: '会同时在所有已启用的书源里搜索。',
      );
    }
    if (_results.isEmpty) {
      return _emptyState(
        context,
        icon: Icons.menu_book_outlined,
        title: '没有搜到',
        message: '换个书名试试，或检查书源是否可用。',
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, _bottomPad),
      itemCount: _results.length,
      itemBuilder: (context, index) => index < 0 || index >= _results.length
          ? const SizedBox.shrink()
          : _resultTile(context, _results[index]),
    );
  }

  Widget _resultTile(BuildContext context, NovelBook book) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: () => _openDetail(context, store, book),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              NovelCover(book: book, width: 54, height: 72),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      zhContent(book.name),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      zhContent(
                        [
                          if (book.author.isNotEmpty) book.author,
                          if (book.sourceName.isNotEmpty) book.sourceName,
                        ].join(' · '),
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (book.lastChapter.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        zh('最新：${book.lastChapter}'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: theme.colorScheme.primary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _search() async {
    if (!mounted) return;
    final key = _controller.text.trim();
    if (key.isEmpty || _searching) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _searching = true;
      _error = null;
    });
    try {
      final results = await _engine.searchAll(key);
      if (!mounted) return;
      setState(() {
        _results = results;
        _searching = false;
        _searched = true;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _searching = false;
        _searched = true;
        _error = '$error';
      });
    }
  }
}

// ---------------------------------------------------------------- 书源

class NovelSourcesPage extends StatefulWidget {
  const NovelSourcesPage({
    super.key,
    required this.store,
    required this.onBackToLobby,
  });

  final NovelStore store;
  final VoidCallback onBackToLobby;

  @override
  State<NovelSourcesPage> createState() => _NovelSourcesPageState();
}

class _NovelSourcesPageState extends State<NovelSourcesPage> {
  late final LegadoEngine _engine = LegadoEngine(widget.store);

  /// 0 书源管理 / 1 书源调试台 / 2 正文净化规则。
  var _subTab = 0;
  final _filterController = TextEditingController();
  var _groupFilter = '';

  /// 测活结果：源 id -> 毫秒，<=0 为失效，未记录为未测。
  final _pingResults = <String, int>{};
  var _pinging = false;
  var _pingDone = 0;

  String? _debugSourceId;
  final _debugKeyController = TextEditingController(text: '凡人修仙传');
  var _debugging = false;
  Map<String, String>? _debugResult;

  /// 调试四步状态：pending 待执行 / running / ok / fail。
  final _debugSteps = <String, String>{
    '搜索': 'pending',
    '详情': 'pending',
    '目录': 'pending',
    '正文': 'pending',
  };

  // 净化规则页状态。
  final _purifySearchController = TextEditingController();
  var _purifyScopeFilter = 'all'; // all/global/source/book
  var _previewSource = '';
  var _previewBook = '';
  final _previewInputController = TextEditingController(
    text: '第一章 初入山门\n\n'
        '【新笔趣阁 www.xbiquge.example】\n\n'
        '韩立看着手中的小绿瓶，心中默念：请记住本站域名 xbiquge.example，求月票求推荐！\n\n'
        '正文开始，风声鹤唳。\n\n'
        '（本章完，未完待续...）',
  );
  String? _previewOutput;

  NovelStore get store => widget.store;

  @override
  void dispose() {
    _filterController.dispose();
    _debugKeyController.dispose();
    _purifySearchController.dispose();
    _previewInputController.dispose();
    super.dispose();
  }

  List<String> _sourceGroups(BookSource source) => source.group
      .split(RegExp(r'[,，]'))
      .map((group) => group.trim())
      .where((group) => group.isNotEmpty)
      .toList();

  List<String> get _allGroups {
    final groups = <String>{};
    for (final source in store.sources) {
      groups.addAll(_sourceGroups(source));
    }
    return groups.toList()..sort();
  }

  List<BookSource> get _visibleSources {
    final key = _filterController.text.trim().toLowerCase();
    return store.sources.where((source) {
      if (_groupFilter.isNotEmpty &&
          !_sourceGroups(source).contains(_groupFilter)) {
        return false;
      }
      if (key.isEmpty) return true;
      return source.name.toLowerCase().contains(key) ||
          source.url.toLowerCase().contains(key) ||
          source.group.toLowerCase().contains(key);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        return SafeArea(
          bottom: false,
          child: Column(
            children: [
              NovelPageHeader(
                title: '书源工作台',
                onBackToLobby: widget.onBackToLobby,
              ),
              _workbenchTabs(context),
              const Divider(height: 1),
              Expanded(
                child: switch (_subTab) {
                  1 => _debugTab(context),
                  2 => _purifyTab(context),
                  _ => _manageTab(context),
                },
              ),
            ],
          ),
        );
      },
    );
  }

  /// PureRead 式下划线页签：书源管理 / 书源调试台 / 正文净化规则。
  Widget _workbenchTabs(BuildContext context) {
    final theme = Theme.of(context);
    const labels = ['书源管理', '书源调试台', '正文净化规则'];
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 2, 8, 0),
      child: Row(
        children: [
          for (var i = 0; i < labels.length; i++)
            Expanded(
              child: InkWell(
                onTap: () => setState(() => _subTab = i),
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                        color: _subTab == i
                            ? theme.colorScheme.primary
                            : Colors.transparent,
                        width: 2.5,
                      ),
                    ),
                  ),
                  child: Text(
                    zh(labels[i]),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight:
                          _subTab == i ? FontWeight.w700 : FontWeight.w500,
                      color: _subTab == i
                          ? theme.colorScheme.primary
                          : theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ---- 书源管理 ----

  Widget _manageTab(BuildContext context) {
    final theme = Theme.of(context);
    final ok = _pingResults.values.where((ms) => ms > 0).length;
    final bad = _pingResults.values.where((ms) => ms <= 0).length;
    final untested = store.sources.length - ok - bad;
    final sources = _visibleSources;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: TextField(
            controller: _filterController,
            decoration: InputDecoration(
              hintText: zh('搜索书源名称 / 地址 / 分组'),
              prefixIcon: const Icon(Icons.search_rounded),
              isDense: true,
            ),
            onChanged: (_) => setState(() {}),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: Row(
            children: [
              Expanded(
                child: _importCard(
                  context,
                  Icons.link_rounded,
                  '链接导入',
                  _importLink,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _importCard(
                  context,
                  Icons.folder_open_outlined,
                  '文件导入',
                  _importFiles,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _importCard(
                  context,
                  Icons.content_paste_rounded,
                  '粘贴导入',
                  _importPaste,
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  zh(
                    '共 ${store.sources.length} 个 · 正常 $ok · '
                    '失效 $bad · 未测 $untested',
                  ),
                  style: TextStyle(
                    fontSize: 12,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: _pinging || store.sources.isEmpty
                    ? null
                    : _pingAll,
                icon: const Icon(Icons.network_ping_rounded, size: 18),
                label: Text(
                  zh(
                    _pinging
                        ? '测活中 $_pingDone/${store.sources.length}'
                        : '批量测活',
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: store.sources.isEmpty ? null : _exportSources,
                icon: const Icon(Icons.ios_share_rounded, size: 18),
                label: Text(zh('导出')),
              ),
            ],
          ),
        ),
        if (_allGroups.isNotEmpty)
          SizedBox(
            height: 44,
            child: Builder(
              builder: (context) {
                final groups = _allGroups;
                return ListView.builder(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
                  itemCount: groups.length + 1,
                  itemBuilder: (context, index) => Padding(
                    padding: EdgeInsets.only(left: index == 0 ? 0 : 8),
                    child: index == 0
                        ? GlassChip(
                            label: '全部',
                            selected: _groupFilter.isEmpty,
                            onTap: () => setState(() => _groupFilter = ''),
                          )
                        : GlassChip(
                            label: groups[index - 1],
                            selected: _groupFilter == groups[index - 1],
                            onTap: () => setState(
                              () => _groupFilter = groups[index - 1],
                            ),
                          ),
                  ),
                );
              },
            ),
          ),
        Expanded(
          child: store.sources.isEmpty
              ? _emptyState(
                  context,
                  icon: Icons.source_outlined,
                  title: '还没有书源',
                  message: '用链接、文件或粘贴导入 Legado 书源 JSON。',
                )
              : sources.isEmpty
              ? _emptyState(
                  context,
                  icon: Icons.search_off_rounded,
                  title: '没有匹配的书源',
                  message: '换个关键词或分组试试。',
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 2, 16, _bottomPad),
                  itemCount: sources.length,
                  itemBuilder: (context, index) =>
                      _sourceCard(context, sources[index]),
                ),
        ),
      ],
    );
  }

  Widget _importCard(
    BuildContext context,
    IconData icon,
    String label,
    VoidCallback onTap,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Column(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: scheme.primaryContainer.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(icon, color: scheme.primary, size: 24),
              ),
              const SizedBox(height: 8),
              Text(zh(label), style: const TextStyle(fontSize: 13)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sourceCard(BuildContext context, BookSource source) {
    final theme = Theme.of(context);
    final ping = _pingResults[source.id];
    final pingText = ping == null
        ? '未测'
        : (ping > 0 ? '正常 ${ping}ms' : '失效');
    final pingColor = ping == null
        ? theme.colorScheme.onSurfaceVariant
        : (ping > 0 ? Colors.green : theme.colorScheme.error);
    Widget tag(String text) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        zhContent(text),
        style: TextStyle(
          fontSize: 10,
          color: theme.colorScheme.onPrimaryContainer,
        ),
      ),
    );
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    zhContent(source.name),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      tag('Legado'),
                      for (final group in _sourceGroups(source)) tag(group),
                      if (source.origin.isNotEmpty) tag(source.origin),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(
                    source.url,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    zh('权重 ${source.weight} · $pingText'),
                    style: TextStyle(fontSize: 12, color: pingColor),
                  ),
                ],
              ),
            ),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Switch(
                  value: source.enabled,
                  onChanged: (value) =>
                      store.setSourceEnabled(source.id, value),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: zh('调试'),
                      icon: const Icon(Icons.bug_report_outlined, size: 20),
                      onPressed: () => setState(() {
                        _debugSourceId = source.id;
                        _debugResult = null;
                        _subTab = 1;
                      }),
                    ),
                    IconButton(
                      tooltip: zh('删除'),
                      icon: const Icon(Icons.delete_outline_rounded, size: 20),
                      onPressed: () => _deleteSource(context, source),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _deleteSource(BuildContext context, BookSource source) async {
    final confirmed = await _confirmDialog(
      context,
      title: '删除这个书源？',
      message: source.name,
      confirmLabel: '删除',
    );
    if (!confirmed || !context.mounted || !mounted) return;
    store.deleteSource(source.id);
    setState(() => _pingResults.remove(source.id));
    if (context.mounted) _toast(context, '已删除书源');
  }

  Future<void> _importText(String text, String origin) async {
    if (text.trim().isEmpty) return;
    // 粘贴/链接拿到超大文本时整串解析会 OOM；书源 JSON 远小于此。
    if (text.length > 32 * 1024 * 1024) {
      if (mounted) _toast(context, '导入失败：内容过大');
      return;
    }
    try {
      final count = await store.importSourcesFromText(text, origin: origin);
      if (mounted) _toast(context, '已导入 $count 个书源');
    } catch (error) {
      if (mounted) _toast(context, '导入失败：$error');
    }
  }

  Future<void> _importFiles() async {
    final List<PlatformFile> files;
    try {
      files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['json', 'js', 'txt'],
      );
    } catch (error) {
      if (mounted) _toast(context, '导入失败：$error');
      return;
    }
    for (final file in files) {
      if (!mounted) return;
      try {
        if (((await file.length()) ?? 0) > 32 * 1024 * 1024) {
          if (mounted) _toast(context, '导入失败：文件过大');
          continue;
        }
        final bytes = file.path != null
            ? await File(file.path!).readAsBytes()
            : await file.readAsBytes();
        if (!mounted) return;
        await _importText(
          utf8.decode(bytes, allowMalformed: true),
          '文件导入',
        );
      } catch (error) {
        if (mounted) _toast(context, '导入失败：$error');
      }
    }
  }

  Future<void> _importPaste() async {
    final text = await _inputDialog(
      context,
      title: '粘贴导入书源',
      hint: '粘贴 Legado 书源 JSON',
      confirmLabel: '导入',
      maxLines: 10,
    );
    if (text == null || !mounted) return;
    await _importText(text, '粘贴导入');
  }

  Future<void> _importLink() async {
    final url = await _inputDialog(
      context,
      title: '链接导入书源',
      hint: '书源 JSON 链接',
      confirmLabel: '导入',
    );
    if (url == null || url.trim().isEmpty || !mounted) return;
    final uri = Uri.tryParse(url.trim());
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      _toast(context, '导入失败：链接不合法');
      return;
    }
    // 此前：无超时可无限挂起、响应整串 join 无上限可 OOM、
    // 出错不关 client、catch 里对已 dispose 的 messenger 弹窗。
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final request = await client
          .getUrl(uri)
          .timeout(const Duration(seconds: 20));
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'Mozilla/5.0 (Linux; Android 13; Mobile) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36',
      );
      final response = await request.close().timeout(
        const Duration(seconds: 30),
      );
      if (response.statusCode != 200) {
        throw Exception('HTTP ${response.statusCode}');
      }
      final chunks = <int>[];
      await for (final chunk in response.timeout(
        const Duration(seconds: 30),
      )) {
        chunks.addAll(chunk);
        if (chunks.length > 32 * 1024 * 1024) {
          throw Exception('内容过大');
        }
      }
      final text = utf8.decode(chunks, allowMalformed: true);
      if (mounted) await _importText(text, '链接导入');
    } catch (error) {
      if (mounted) _toast(context, '导入失败：$error');
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _exportSources() async {
    final String json;
    try {
      json = await store.exportSourcesJson();
    } catch (error) {
      if (mounted) _toast(context, '导出失败：$error');
      return;
    }
    if (!mounted) return;
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.copy_rounded),
              title: Text(zh('复制书源 JSON')),
              onTap: () => Navigator.of(context).pop('copy'),
            ),
            ListTile(
              leading: const Icon(Icons.share_rounded),
              title: Text(zh('分享书源 JSON')),
              onTap: () => Navigator.of(context).pop('share'),
            ),
          ],
        ),
      ),
    );
    if (action == null || !mounted) return;
    try {
      if (action == 'copy') {
        await Clipboard.setData(ClipboardData(text: json));
        if (mounted) _toast(context, '已复制书源 JSON');
      } else {
        // as 强转：render object 不是 RenderBox 时直接抛类型错误。
        final render = context.findRenderObject();
        final box = render is RenderBox ? render : null;
        await SharePlus.instance.share(
          ShareParams(
            text: json,
            subject: zh('仓鼠小说书源'),
            sharePositionOrigin: box == null || !box.hasSize
                ? null
                : box.localToGlobal(Offset.zero) & box.size,
          ),
        );
      }
    } catch (error) {
      // 分享/剪贴板超限等此前是未捕获异步异常。
      if (mounted) _toast(context, '导出失败：$error');
    }
  }

  /// 批量测活：全部源 ping，每批 8 个并发，进度实时刷新。
  Future<void> _pingAll() async {
    if (!mounted || _pinging) return;
    final sources = store.sources.toList();
    setState(() {
      _pinging = true;
      _pingDone = 0;
    });
    for (var start = 0; start < sources.length; start += 8) {
      final batch = sources.skip(start).take(8).toList();
      await Future.wait([
        for (final source in batch)
          () async {
            var ms = -1;
            try {
              ms = await _engine.ping(source);
            } catch (_) {
              ms = -1;
            }
            if (!mounted) return;
            setState(() {
              _pingResults[source.id] = ms;
              _pingDone++;
            });
          }(),
      ]);
      if (!mounted) return;
    }
    if (!mounted) return;
    setState(() => _pinging = false);
    final ok = _pingResults.values.where((ms) => ms > 0).length;
    if (mounted) _toast(context, '测活完成：正常 $ok / ${sources.length}');
  }

  // ---- 书源调试台 ----

  Widget _debugTab(BuildContext context) {
    if (store.sources.isEmpty) {
      return _emptyState(
        context,
        icon: Icons.bug_report_outlined,
        title: '还没有书源',
        message: '先在书源管理里导入书源，再来这里调试。',
        actions: [
          FilledButton.tonal(
            onPressed: () => setState(() => _subTab = 0),
            child: Text(zh('去导入')),
          ),
        ],
      );
    }
    final source = store.sources.firstWhere(
      (item) => item.id == _debugSourceId,
      orElse: () => store.sources.first,
    );
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, _bottomPad),
      children: [
        DropdownButtonFormField<String>(
          value: source.id,
          decoration: InputDecoration(
            labelText: zh('选择调试书源'),
            border: const OutlineInputBorder(),
          ),
          items: [
            // 重复 id 会让 DropdownButton 断言闪退，按 id 去重。
            for (final item in {
              for (final s in store.sources) s.id: s,
            }.values)
              DropdownMenuItem(
                value: item.id,
                child: Text(
                  zhContent(item.name),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: (value) => setState(() {
            _debugSourceId = value;
            _debugResult = null;
            _debugSteps.updateAll((key, _) => 'pending');
          }),
        ),
        const SizedBox(height: 14),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                controller: _debugKeyController,
                decoration: InputDecoration(
                  labelText: zh('测试搜索词'),
                  border: const OutlineInputBorder(),
                ),
                onSubmitted: (_) {
                  if (!_debugging) _runDebug(source);
                },
              ),
            ),
            const SizedBox(width: 12),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                padding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(28),
                ),
              ),
              onPressed: _debugging ? null : () => _runDebug(source),
              icon: _debugging
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.play_arrow_rounded),
              label: Text(zh(_debugging ? '调试中…' : '开始调试')),
            ),
          ],
        ),
        const SizedBox(height: 18),
        for (final (index, step) in const [
          (1, '搜索'),
          (2, '详情'),
          (3, '目录'),
          (4, '正文'),
        ])
          _debugStepCard(context, index, step),
        _snapshotCard(
          context,
          title: '原始正文快照',
          body: _debugResult?['原始正文'],
          placeholder: '运行调试后将在此展示抓取到的原始正文。',
        ),
        _snapshotCard(
          context,
          title: '净化后正文预览 (ContentSanitizer)',
          body: _debugResult?['净化后正文'],
          placeholder: '等待净化结果...',
        ),
        if (_debugResult != null &&
            _debugResult!.containsKey('调试')) ...[
          const SizedBox(height: 4),
          Text(
            _debugResult!['调试']!,
            style: TextStyle(color: theme.colorScheme.error),
          ),
        ],
      ],
    );
  }

  Widget _debugStepCard(BuildContext context, int index, String step) {
    final theme = Theme.of(context);
    const english = {
      '搜索': 'search',
      '详情': 'detail',
      '目录': 'toc',
      '正文': 'content',
    };
    final status = _debugSteps[step] ?? 'pending';
    final detail = _debugResult?[step];
    final (badge, badgeColor) = switch (status) {
      'running' => ('运行中', theme.colorScheme.primaryContainer),
      'ok' => ('成功', Colors.green.withValues(alpha: 0.16)),
      'fail' => ('失败', theme.colorScheme.errorContainer),
      _ => ('待执行', theme.colorScheme.surfaceContainerHighest),
    };
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    zh('$index. $step (${english[step]})'),
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (status == 'running')
                  const Padding(
                    padding: EdgeInsets.only(right: 8),
                    child: SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                  decoration: BoxDecoration(
                    color: badgeColor,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    zh(badge),
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
            if (detail != null && detail != '未执行') ...[
              const SizedBox(height: 8),
              SelectableText(
                detail,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.45,
                  color: status == 'fail'
                      ? theme.colorScheme.error
                      : theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _snapshotCard(
    BuildContext context, {
    required String title,
    required String? body,
    required String placeholder,
  }) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              zh(title),
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            SelectableText(
              (body == null || body.isEmpty)
                  ? zh(placeholder)
                  : _capText(body),
              style: TextStyle(
                fontSize: 13,
                height: 1.5,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _runDebug(BookSource source) async {
    if (!mounted || _debugging) return;
    final key = _debugKeyController.text.trim().isEmpty
        ? '凡人修仙传'
        : _debugKeyController.text.trim();
    setState(() {
      _debugging = true;
      _debugResult = null;
      _debugSteps.updateAll((step, _) => 'pending');
    });
    try {
      final result = await _engine.testSource(
        source,
        key,
        onStep: (step, status, detail) {
          if (!mounted) return;
          setState(() {
            _debugSteps[step] = status;
            if (detail.isNotEmpty) {
              _debugResult = {...?_debugResult, step: detail};
            }
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _debugResult = result;
        _debugging = false;
        for (final step in _debugSteps.keys) {
          final value = result[step] ?? '';
          _debugSteps[step] = value.startsWith('成功')
              ? 'ok'
              : value == '未执行'
                  ? 'pending'
                  : 'fail';
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _debugResult = {'调试': '失败：$error'};
        _debugging = false;
      });
    }
  }

  // ---- 正文净化规则 ----

  Widget _purifyTab(BuildContext context) {
    final theme = Theme.of(context);
    final keyword = _purifySearchController.text.trim().toLowerCase();
    final rules = store.purifyRules.where((rule) {
      if (_purifyScopeFilter != 'all' &&
          rule.scopeType != _purifyScopeFilter) {
        return false;
      }
      if (keyword.isEmpty) return true;
      return rule.name.toLowerCase().contains(keyword) ||
          rule.pattern.toLowerCase().contains(keyword);
    }).toList();
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, _bottomPad),
      children: [
        TextField(
          controller: _purifySearchController,
          decoration: InputDecoration(
            hintText: zh('搜索规则名称或正则 ...'),
            prefixIcon: const Icon(Icons.search_rounded),
            border: const OutlineInputBorder(),
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 14),
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              padding:
                  const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(28),
              ),
            ),
            onPressed: _addPurifyRule,
            icon: const Icon(Icons.add_rounded),
            label: Text(zh('新增规则')),
          ),
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (value, label) in const [
              ('all', '全部作用域'),
              ('global', '全局'),
              ('source', '指定书源'),
              ('book', '指定书籍'),
            ])
              ChoiceChip(
                label: Text(zh(label)),
                selected: _purifyScopeFilter == value,
                showCheckmark: true,
                onSelected: (_) =>
                    setState(() => _purifyScopeFilter = value),
              ),
          ],
        ),
        const SizedBox(height: 18),
        if (rules.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 18),
            child: Text(
              zh('暂无匹配的净化规则'),
              textAlign: TextAlign.center,
              style: TextStyle(
                color: theme.colorScheme.onSurfaceVariant,
                fontSize: 15,
              ),
            ),
          )
        else
          for (final rule in rules) _purifyCard(context, rule),
        const SizedBox(height: 10),
        _purifyPreviewCard(context),
      ],
    );
  }

  /// PureRead 式实时净化预览 (ContentSanitizer)。
  Widget _purifyPreviewCard(BuildContext context) {
    final theme = Theme.of(context);
    // 去重+去空：同名源/同名书或空名与 '' 项重复都会让下拉断言闪退。
    final sourceNames = _uniqueNames([
      for (final source in store.sources) source.name,
    ]);
    final bookNames = _uniqueNames([
      for (final book in store.shelf) book.name,
    ]);
    if (_previewSource.isNotEmpty && !sourceNames.contains(_previewSource)) {
      _previewSource = '';
    }
    if (_previewBook.isNotEmpty && !bookNames.contains(_previewBook)) {
      _previewBook = '';
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    zh('实时净化预览\n(ContentSanitizer)'),
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      height: 1.3,
                    ),
                  ),
                ),
                FilledButton.tonalIcon(
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(28),
                    ),
                  ),
                  onPressed: () {
                    // 超大粘贴文本同步跑全部正则会卡死 UI 线程。
                    if (_previewInputController.text.length > 200000) {
                      _toast(context, '待净化文本过长，请删减后再预览');
                      return;
                    }
                    setState(() {
                      _previewOutput = store.previewPurify(
                        _previewInputController.text,
                        sourceName: _previewSource,
                        bookName: _previewBook,
                      );
                    });
                  },
                  icon: const Icon(Icons.cleaning_services_outlined, size: 18),
                  label: Text(zh('运行净化')),
                ),
              ],
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<String>(
              value: _previewSource,
              decoration: InputDecoration(
                labelText: zh('模拟书源作用域'),
                border: const OutlineInputBorder(),
              ),
              items: [
                DropdownMenuItem(
                  value: '',
                  child: Text(zh('仅全局 / 不限书源')),
                ),
                for (final name in sourceNames)
                  DropdownMenuItem(
                    value: name,
                    child: Text(
                      zhContent(name),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (value) =>
                  setState(() => _previewSource = value ?? ''),
            ),
            const SizedBox(height: 14),
            DropdownButtonFormField<String>(
              value: _previewBook,
              decoration: InputDecoration(
                labelText: zh('模拟书籍作用域'),
                border: const OutlineInputBorder(),
              ),
              items: [
                DropdownMenuItem(
                  value: '',
                  child: Text(zh('不限书籍')),
                ),
                for (final name in bookNames)
                  DropdownMenuItem(
                    value: name,
                    child: Text(
                      zhContent(name),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (value) =>
                  setState(() => _previewBook = value ?? ''),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _previewInputController,
              minLines: 6,
              maxLines: 12,
              decoration: InputDecoration(
                labelText: zh('待净化原始文本'),
                alignLabelWithHint: true,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              zh('净化输出预览'),
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest
                    .withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(12),
              ),
              child: SelectableText(
                _previewOutput == null
                    ? zh('点「运行净化」后在此预览结果。')
                    : _capText(_previewOutput!),
                style: TextStyle(
                  fontSize: 13,
                  height: 1.55,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _scopeLabel(PurifyRule rule) {
    return switch (rule.scopeType) {
      'source' => '指定书源：${rule.scopeValue}',
      'book' => '指定书籍：${rule.scopeValue}',
      _ => '全局',
    };
  }

  Widget _purifyCard(BuildContext context, PurifyRule rule) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    zhContent(rule.name),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    zh('正则：${rule.pattern}'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  Text(
                    zh(
                      '替换为：${rule.replacement.isEmpty ? '（删除）' : rule.replacement}'
                      ' · ${_scopeLabel(rule)}',
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Switch(
                  value: rule.enabled,
                  onChanged: (value) => _setRuleEnabled(rule, value),
                ),
                IconButton(
                  tooltip: zh('删除'),
                  icon: const Icon(Icons.delete_outline_rounded, size: 20),
                  onPressed: () => _deleteRule(context, rule),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _setRuleEnabled(PurifyRule rule, bool enabled) {
    store.savePurifyRule(rule.copyWith(enabled: enabled));
    setState(() {});
  }

  Future<void> _deleteRule(BuildContext context, PurifyRule rule) async {
    final confirmed = await _confirmDialog(
      context,
      title: '删除这条规则？',
      message: rule.name,
      confirmLabel: '删除',
    );
    if (!confirmed || !context.mounted || !mounted) return;
    store.deletePurifyRule(rule.id);
    setState(() {});
    if (context.mounted) _toast(context, '已删除规则');
  }

  Future<void> _addPurifyRule() async {
    final nameController = TextEditingController();
    final patternController = TextEditingController();
    final replacementController = TextEditingController();
    var scopeType = 'global';
    var scopeValue = '';
    final created = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          final scopeItems = scopeType == 'source'
              ? _uniqueNames([for (final s in store.sources) s.name])
              : scopeType == 'book'
              ? _uniqueNames([for (final b in store.shelf) b.name])
              : <String>[];
          if (scopeItems.isNotEmpty && !scopeItems.contains(scopeValue)) {
            scopeValue = scopeItems.first;
          }
          // 输入框统一描边+弹窗底色填充：浮动标签压在边框开口处，
          // 填充色与弹窗一致才不会被边框挡住半截。
          final dialogSurface =
              Theme.of(context).colorScheme.surfaceContainerHigh;
          InputDecoration fieldDecoration(String label, {String? hint}) =>
              InputDecoration(
                labelText: zh(label),
                hintText: hint == null ? null : zh(hint),
                isDense: true,
                filled: true,
                fillColor: dialogSurface,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(
                    color: Theme.of(context).colorScheme.outline,
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(
                    color: Theme.of(context).colorScheme.primary,
                    width: 1.6,
                  ),
                ),
              );
          return AlertDialog(
            title: Text(zh('新增净化规则')),
            content: SingleChildScrollView(
              // 顶部留白：首个输入框聚焦时浮动标签上浮到边框，
              // 没留白会被滚动区顶边裁掉半截。
              padding: const EdgeInsets.only(top: 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: nameController,
                    autofocus: true,
                    decoration: fieldDecoration('规则名称'),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: patternController,
                    decoration: fieldDecoration(
                      '正则表达式',
                      hint: '例如：本书首发.*',
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: replacementController,
                    decoration: fieldDecoration('替换为（留空即删除）'),
                  ),
                  const SizedBox(height: 16),
                  Text(zh('作用域')),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      ChoiceChip(
                        label: Text(zh('全局')),
                        selected: scopeType == 'global',
                        onSelected: (_) => setDialogState(() {
                          scopeType = 'global';
                          scopeValue = '';
                        }),
                      ),
                      ChoiceChip(
                        label: Text(zh('指定书源')),
                        selected: scopeType == 'source',
                        onSelected: store.sources.isEmpty
                            ? null
                            : (_) => setDialogState(() {
                                scopeType = 'source';
                                scopeValue = store.sources.first.name;
                              }),
                      ),
                      ChoiceChip(
                        label: Text(zh('指定书籍')),
                        selected: scopeType == 'book',
                        onSelected: store.shelf.isEmpty
                            ? null
                            : (_) => setDialogState(() {
                                scopeType = 'book';
                                scopeValue = store.shelf.first.name;
                              }),
                      ),
                    ],
                  ),
                  if (scopeItems.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      value: scopeValue,
                      decoration: fieldDecoration(
                        scopeType == 'source' ? '选择书源' : '选择书籍',
                      ),
                      items: [
                        for (final item in scopeItems)
                          DropdownMenuItem(
                            value: item,
                            child: Text(
                              zhContent(item),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (value) =>
                          setDialogState(() => scopeValue = value ?? ''),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: Text(zh('取消')),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: Text(zh('添加')),
              ),
            ],
          );
        },
      ),
    );
    // 三个 controller 此前永不 dispose；延后到退出动画结束再释放，
    // 避免动画中的 TextField 用到已 dispose 的 controller。
    final name = nameController.text.trim();
    final pattern = patternController.text.trim();
    final replacement = replacementController.text;
    unawaited(
      Future<void>.delayed(const Duration(milliseconds: 400), () {
        nameController.dispose();
        patternController.dispose();
        replacementController.dispose();
      }),
    );
    if (created != true || !mounted) return;
    if (name.isEmpty || pattern.isEmpty) {
      _toast(context, '名称和正则不能为空');
      return;
    }
    try {
      RegExp(pattern);
    } catch (_) {
      _toast(context, '正则表达式不合法');
      return;
    }
    store.savePurifyRule(
      PurifyRule(
        id: 'rule-${DateTime.now().millisecondsSinceEpoch}',
        name: name,
        pattern: pattern,
        replacement: replacement,
        enabled: true,
        scopeType: scopeType,
        scopeValue: scopeType == 'global' ? '' : scopeValue,
      ),
    );
    setState(() {});
    _toast(context, '已添加净化规则');
  }
}

// ---------------------------------------------------------------- 设置

class NovelSettingsPage extends StatefulWidget {
  const NovelSettingsPage({
    super.key,
    required this.store,
    required this.onBackToLobby,
    required this.onReloadFonts,
  });

  final NovelStore store;
  final VoidCallback onBackToLobby;

  /// 导入字体后重新注册 FontLoader（novel_app 的 loadNovelFonts）。
  final Future<void> Function() onReloadFonts;

  @override
  State<NovelSettingsPage> createState() => _NovelSettingsPageState();
}

class _NovelSettingsPageState extends State<NovelSettingsPage> {
  late Future<int> _cacheSizeFuture;
  late Future<int> _cacheCountFuture;
  late Future<List<File>> _snapshotsFuture;
  late double _ttsRate;
  late double _ttsPitch;
  var _packFonts = true;

  NovelStore get store => widget.store;

  /// PureRead 显示名 -> 仓鼠主题名。
  static const _themes = [
    ('OLED纯黑', 'OLED纯黑', Color(0xFF000000)),
    ('纸白', '素白护眼', Color(0xFFF7F3EA)),
    ('羊皮纸', '羊皮纸感', Color(0xFFF3E9D2)),
    ('静谧暗夜', '静谧暗夜', Color(0xFF1E2430)),
    ('护眼', '护眼', Color(0xFFDCE8D2)),
  ];
  static const _pageModes = [('scroll', '上下滚动'), ('page', '左右翻页')];

  String get _themeLabel {
    for (final theme in _themes) {
      if (theme.$1 == store.themeName) return theme.$2;
    }
    return store.themeName;
  }

  @override
  void initState() {
    super.initState();
    _refreshCache();
    _snapshotsFuture = _snapshots();
    _ttsRate = store.ttsRate;
    _ttsPitch = store.ttsPitch;
  }

  void _refreshCache() {
    // catchError 兜底：扫目录失败不能变成未捕获异步异常，
    // 也不能让 FutureBuilder 永远停在「计算中」。
    _cacheSizeFuture = store.cacheSize().catchError((Object _) => 0);
    _cacheCountFuture = store.cacheFileCount().catchError((Object _) => 0);
  }

  Future<List<File>> _snapshots() =>
      store.listSnapshots().catchError((Object _) => <File>[]);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        return SafeArea(
          bottom: false,
          child: Column(
            children: [
              NovelPageHeader(
                title: '设置与备份',
                onBackToLobby: widget.onBackToLobby,
                actions: [
                  IconButton(
                    tooltip: zh('刷新'),
                    icon: const Icon(Icons.refresh_rounded),
                    onPressed: () => setState(() {
                      _refreshCache();
                      _snapshotsFuture = _snapshots();
                    }),
                  ),
                ],
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, _bottomPad),
                  children: [
                    _backupCard(context),
                    _snapshotCard(context),
                    _cacheCard(context),
                    _themeFontCard(context),
                    _section(context, '翻页方式', [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final mode in _pageModes)
                              ChoiceChip(
                                label: Text(zh(mode.$2)),
                                selected: store.pageMode == mode.$1,
                                onSelected: (_) => store.updateSettings(
                                  (s) => s.pageMode = mode.$1,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ]),
                    _section(context, '听书', [
                      _sliderRow(
                        context,
                        '语速',
                        _ttsRate,
                        (value) => setState(() => _ttsRate = value),
                        (value) =>
                            store.updateSettings((s) => s.ttsRate = value),
                      ),
                      _sliderRow(
                        context,
                        '音调',
                        _ttsPitch,
                        (value) => setState(() => _ttsPitch = value),
                        (value) =>
                            store.updateSettings((s) => s.ttsPitch = value),
                      ),
                    ]),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _settingsCard(
    BuildContext context, {
    required IconData icon,
    required String title,
    String? subtitle,
    required List<Widget> children,
  }) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, size: 22, color: theme.colorScheme.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        zh(title),
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 3),
                        Text(
                          zh(subtitle),
                          style: TextStyle(
                            fontSize: 12.5,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            ...children,
          ],
        ),
      ),
    );
  }

  Widget _backupCard(BuildContext context) {
    final theme = Theme.of(context);
    return _settingsCard(
      context,
      icon: Icons.inventory_2_outlined,
      title: '本地整库备份与恢复',
      subtitle: '导出或校验导入本地整库备份包',
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest
                .withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.info_outline_rounded,
                    size: 16,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    zh('备份范围说明'),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                zh('包含：书架元数据、分组、阅读进度、书签、书源、净化规则、阅读主题与设置。'),
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.5,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                zh('不包含：在线章节正文缓存及本地大 TXT / EPUB 原始文件本身；恢复后原本地路径失效时，可在书架重新关联源文件，原阅读进度与书签完整保留。'),
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.5,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: Text(zh('导出时打包自定义字体 (.ttf / .otf)')),
            ),
            Switch(
              value: _packFonts,
              onChanged: (value) => setState(() => _packFonts = value),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            FilledButton.icon(
              style: FilledButton.styleFrom(
                padding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(28),
                ),
              ),
              onPressed: _exportBackupFile,
              icon: const Icon(Icons.download_rounded, size: 18),
              label: Text(zh('导出备份')),
            ),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                padding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(28),
                ),
              ),
              onPressed: _importBackupFile,
              icon: const Icon(Icons.upload_rounded, size: 18),
              label: Text(zh('导入并校验')),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 4,
          children: [
            TextButton.icon(
              onPressed: _exportBackupToPath,
              icon: const Icon(Icons.folder_outlined, size: 18),
              label: Text(zh('指定路径导出')),
            ),
            TextButton.icon(
              onPressed: _exportBackupCopy,
              icon: const Icon(Icons.copy_rounded, size: 18),
              label: Text(zh('复制备份')),
            ),
            TextButton.icon(
              onPressed: _importBackupPaste,
              icon: const Icon(Icons.content_paste_rounded, size: 18),
              label: Text(zh('粘贴导入')),
            ),
          ],
        ),
      ],
    );
  }

  Widget _snapshotCard(BuildContext context) {
    final theme = Theme.of(context);
    return _settingsCard(
      context,
      icon: Icons.history_rounded,
      title: '数据库自动快照',
      subtitle: '升级迁移或执行恢复前自动生成，滚动保留最近 3 份安全快照',
      children: [
        FutureBuilder<List<File>>(
          future: _snapshotsFuture,
          builder: (context, snapshot) {
            final files = snapshot.data ?? const <File>[];
            final text = files.isEmpty
                ? '暂无历史快照（执行恢复前会自动生成）'
                : '已有 ${files.length} 份快照，最近一份 ${_snapshotTime(files.first)}';
            return Text(
              zh(text),
              style: TextStyle(
                fontSize: 13,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            );
          },
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 10,
          children: [
            OutlinedButton.icon(
              onPressed: _createSnapshot,
              icon: const Icon(Icons.camera_alt_outlined, size: 18),
              label: Text(zh('立即快照')),
            ),
            OutlinedButton.icon(
              onPressed: _restoreSnapshot,
              icon: const Icon(Icons.restore_rounded, size: 18),
              label: Text(zh('恢复最近快照')),
            ),
          ],
        ),
      ],
    );
  }

  String _snapshotTime(File file) {
    final match = RegExp(r'snapshot-(\d+)\.json').firstMatch(file.path);
    final millis = int.tryParse(match?.group(1) ?? '');
    // 畸形文件名的大数字会让 DateTime 构造抛 RangeError 带崩 build。
    if (millis == null || millis < 0 || millis > 4102444800000) return '';
    final time = DateTime.fromMillisecondsSinceEpoch(millis);
    String two(int value) => value.toString().padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}';
  }

  Widget _cacheCard(BuildContext context) {
    final theme = Theme.of(context);
    return _settingsCard(
      context,
      icon: Icons.cleaning_services_outlined,
      title: '章节缓存管理',
      subtitle: '清理在线章节正文缓存与临时文件，不影响书架、阅读进度与书签',
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  FutureBuilder<int>(
                    future: _cacheSizeFuture,
                    builder: (context, snapshot) => Text(
                      snapshot.data == null
                          ? zh('计算中…')
                          : _formatBytes(snapshot.data!),
                      style: const TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const SizedBox(height: 2),
                  FutureBuilder<int>(
                    future: _cacheCountFuture,
                    builder: (context, snapshot) => Text(
                      zh('已缓存 ${snapshot.data ?? 0} 个在线章节文件'),
                      style: TextStyle(
                        fontSize: 12.5,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(28),
                ),
              ),
              onPressed: _clearCache,
              icon: const Icon(Icons.delete_sweep_outlined, size: 18),
              label: Text(zh('清理章节缓存')),
            ),
          ],
        ),
      ],
    );
  }

  Widget _themeFontCard(BuildContext context) {
    final theme = Theme.of(context);
    return _settingsCard(
      context,
      icon: Icons.palette_outlined,
      title: '阅读主题与字体',
      subtitle: '预设阅读配色、排版主题切换与本地自定义字体管理',
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final item in _themes)
              ChoiceChip(
                avatar: Container(
                  width: 16,
                  height: 16,
                  decoration: BoxDecoration(
                    color: item.$3,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: theme.colorScheme.outlineVariant,
                    ),
                  ),
                ),
                label: Text(zh(item.$2)),
                selected: store.themeName == item.$1,
                showCheckmark: true,
                onSelected: (_) =>
                    store.updateSettings((s) => s.themeName = item.$1),
              ),
          ],
        ),
        const SizedBox(height: 14),
        Text(
          zh('当前主题：$_themeLabel'),
          style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 4),
        Text(
          zh('当前字体：${store.fontName.isEmpty ? '系统默认字体' : store.fontName}'),
          style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ChoiceChip(
              label: Text(zh('系统默认')),
              selected: store.fontName.isEmpty,
              onSelected: (_) => store.updateSettings((s) => s.fontName = ''),
            ),
            for (final font in store.importedFonts)
              if ((font['name'] ?? '').isNotEmpty)
                ChoiceChip(
                  label: Text(
                    zhContent(font['name']!),
                    style: TextStyle(fontFamily: font['name']),
                  ),
                  selected: store.fontName == font['name'],
                  onSelected: (_) => store.updateSettings(
                    (s) => s.fontName = font['name']!,
                  ),
                ),
          ],
        ),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              padding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(28),
              ),
            ),
            onPressed: _importFont,
            icon: const Icon(Icons.font_download_outlined, size: 18),
            label: Text(zh('导入字体')),
          ),
        ),
      ],
    );
  }

  Widget _section(
    BuildContext context,
    String title,
    List<Widget> children,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
            child: Text(
              zh(title),
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Card(
            child: Column(
              children: [
                for (var i = 0; i < children.length; i++) ...[
                  if (i > 0) const Divider(height: 1, indent: 16),
                  children[i],
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _sliderRow(
    BuildContext context,
    String label,
    double value,
    ValueChanged<double> onChanged,
    ValueChanged<double> onChangeEnd,
  ) {
    // 损坏设置里的 NaN/Infinity 会让 Slider 断言闪退，先归一化。
    final safe = value.isFinite ? value.clamp(0.5, 2.0) : 1.0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: Row(
        children: [
          SizedBox(width: 44, child: Text(zh(label))),
          Expanded(
            child: Slider(
              value: safe,
              min: 0.5,
              max: 2.0,
              divisions: 30,
              label: safe.toStringAsFixed(2),
              onChanged: onChanged,
              onChangeEnd: onChangeEnd,
            ),
          ),
          SizedBox(
            width: 44,
            child: Text(
              safe.toStringAsFixed(2),
              textAlign: TextAlign.end,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _exportBackupCopy() async {
    try {
      final backup = await store.exportBackup(includeFonts: _packFonts);
      await Clipboard.setData(ClipboardData(text: backup));
      if (mounted) _toast(context, '已复制备份 JSON');
    } catch (error) {
      if (mounted) _toast(context, '导出失败：$error');
    }
  }

  Future<void> _exportBackupFile() async {
    try {
      final backup = await store.exportBackup(includeFonts: _packFonts);
      final stamp = DateTime.now().millisecondsSinceEpoch;
      final file = File('${store.rootDir.path}/cangshu-novel-backup-$stamp.json');
      await file.writeAsString(backup, flush: true);
      if (!mounted) return;
      final render = context.findRenderObject();
      final box = render is RenderBox ? render : null;
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path)],
          subject: zh('仓鼠小说备份'),
          sharePositionOrigin: box == null || !box.hasSize
              ? null
              : box.localToGlobal(Offset.zero) & box.size,
        ),
      );
    } catch (error) {
      if (mounted) _toast(context, '导出失败：$error');
    }
  }

  Future<void> _exportBackupToPath() async {
    try {
      final backup = await store.exportBackup(includeFonts: _packFonts);
      final saved = await FilePicker.saveFile(
        fileName:
            'cangshu-novel-backup-${DateTime.now().toIso8601String().substring(0, 10)}.json',
        bytes: Uint8List.fromList(utf8.encode(backup)),
        mimeType: 'application/json',
      );
      if (mounted && saved != null) _toast(context, '备份已保存');
    } catch (error) {
      if (mounted) _toast(context, '导出失败：$error');
    }
  }

  Future<void> _importBackupText(String text) async {
    if (text.trim().isEmpty) return;
    final Map<String, int> summary;
    try {
      summary = store.validateBackup(text);
    } catch (error) {
      if (mounted) _toast(context, '备份校验失败：$error');
      return;
    }
    if (!mounted) return;
    final confirmed = await _confirmDialog(
      context,
      title: '导入并校验通过',
      message: '备份包含书架 ${summary['shelf']} 本、书源 ${summary['sources']} 个、'
          '净化规则 ${summary['purifyRules']} 条'
          '${(summary['fonts'] ?? 0) > 0 ? '、字体 ${summary['fonts']} 个' : ''}。\n'
          '将恢复到本机，恢复前会自动生成快照。',
      confirmLabel: '导入',
    );
    if (!confirmed || !mounted) return;
    try {
      await store.importBackup(text);
      await widget.onReloadFonts();
      if (mounted) {
        setState(() {
          _refreshCache();
          _snapshotsFuture = _snapshots();
          _ttsRate = store.ttsRate;
          _ttsPitch = store.ttsPitch;
        });
        _toast(context, '已导入备份');
      }
    } catch (error) {
      if (mounted) _toast(context, '导入失败：$error');
    }
  }

  Future<void> _importBackupPaste() async {
    final text = await _inputDialog(
      context,
      title: '导入备份',
      hint: '粘贴备份 JSON',
      confirmLabel: '导入',
      maxLines: 10,
    );
    if (text == null || !mounted) return;
    await _importBackupText(text);
  }

  Future<void> _importBackupFile() async {
    final List<PlatformFile> files;
    try {
      files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['json', 'txt'],
      );
    } catch (error) {
      if (mounted) _toast(context, '导入失败：$error');
      return;
    }
    if (files.isEmpty || !mounted) return;
    try {
      final file = files.first;
      if (((await file.length()) ?? 0) > 128 * 1024 * 1024) {
        if (mounted) _toast(context, '导入失败：备份文件过大');
        return;
      }
      final bytes = file.path != null
          ? await File(file.path!).readAsBytes()
          : await file.readAsBytes();
      if (!mounted) return;
      await _importBackupText(utf8.decode(bytes, allowMalformed: true));
    } catch (error) {
      if (mounted) _toast(context, '导入失败：$error');
    }
  }

  Future<void> _createSnapshot() async {
    try {
      final file = await store.createSnapshot();
      if (!mounted) return;
      setState(() => _snapshotsFuture = _snapshots());
      _toast(context, file == null ? '快照生成失败' : '已生成快照');
    } catch (error) {
      if (mounted) _toast(context, '快照生成失败：$error');
    }
  }

  Future<void> _restoreSnapshot() async {
    final confirmed = await _confirmDialog(
      context,
      title: '恢复最近快照？',
      message: '书架、书源与设置将回到最近一份快照时的状态。',
      confirmLabel: '恢复',
    );
    if (!confirmed || !mounted) return;
    try {
      final restored = await store.restoreLatestSnapshot();
      if (!mounted) return;
      setState(() {
        _refreshCache();
        _snapshotsFuture = _snapshots();
        _ttsRate = store.ttsRate;
        _ttsPitch = store.ttsPitch;
      });
      _toast(context, restored ? '已恢复快照' : '暂无快照可恢复');
    } catch (error) {
      if (mounted) _toast(context, '恢复失败：$error');
    }
  }

  Future<void> _clearCache() async {
    try {
      await store.clearCache();
      if (!mounted) return;
      setState(_refreshCache);
      _toast(context, '已清理章节缓存');
    } catch (error) {
      if (mounted) _toast(context, '清理失败：$error');
    }
  }

  Future<void> _importFont() async {
    final List<PlatformFile> files;
    try {
      files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['ttf', 'otf'],
      );
    } catch (error) {
      if (mounted) _toast(context, '字体导入失败：$error');
      return;
    }
    if (files.isEmpty || !mounted) return;
    var last = '';
    for (final file in files) {
      try {
        if (((await file.length()) ?? 0) > 32 * 1024 * 1024) continue;
        // 文件名去路径分隔符，防 ../ 写到 fonts 目录外。
        final safeName = file.name.replaceAll(RegExp(r'[/\\]'), '_');
        if (file.path != null) {
          last = await store.importFontFile(file.path!, safeName);
        } else {
          final fontsDir = store.fontsDir;
          await fontsDir.create(recursive: true);
          final dest = File('${fontsDir.path}/$safeName');
          await dest.writeAsBytes(await file.readAsBytes(), flush: true);
          last = await store.importFontFile(dest.path, safeName);
        }
      } catch (_) {}
    }
    await widget.onReloadFonts();
    if (!mounted) return;
    if (last.isNotEmpty) {
      store.updateSettings((s) => s.fontName = last);
      _toast(context, '已导入 ${files.length} 个字体并启用');
    } else {
      _toast(context, '字体导入失败');
    }
  }
}

// ---------------------------------------------------------------- 详情

class NovelBookDetailPage extends StatefulWidget {
  const NovelBookDetailPage({
    super.key,
    required this.store,
    required this.book,
  });

  final NovelStore store;
  final NovelBook book;

  @override
  State<NovelBookDetailPage> createState() => _NovelBookDetailPageState();
}

class _NovelBookDetailPageState extends State<NovelBookDetailPage> {
  late final LegadoEngine _engine = LegadoEngine(widget.store);
  late NovelBook _book = widget.book;
  var _toc = <NovelChapterRef>[];
  var _loadingToc = false;
  String? _tocError;

  /// 目录加载代次（换源/重试竞态时旧结果作废）+ 换源防重入。
  var _tocSeq = 0;
  var _changingSource = false;

  NovelStore get store => widget.store;
  bool get _isLocal => _book.localType.isNotEmpty;
  bool get _onShelf => store.isOnShelf(_book.id);

  @override
  void initState() {
    super.initState();
    if (!_isLocal) unawaited(_loadDetail());
  }

  Future<void> _loadDetail() async {
    if (!mounted) return;
    setState(() {
      _loadingToc = true;
      _tocError = null;
    });
    // 先拉详情补全简介/最新章节，保留本地进度与分组。
    try {
      final info = await _engine.bookInfo(_book);
      if (!mounted) return;
      setState(() {
        // copyWith 不带 id/sourceId，手动拼：详情字段取 info，
        // id/进度/分组保留本地的。
        _book = NovelBook(
          id: _book.id,
          sourceId: _book.sourceId,
          sourceName: info.sourceName.isNotEmpty
              ? info.sourceName
              : _book.sourceName,
          name: info.name.isNotEmpty ? info.name : _book.name,
          author: info.author.isNotEmpty ? info.author : _book.author,
          cover: info.cover.isNotEmpty ? info.cover : _book.cover,
          intro: info.intro.isNotEmpty ? info.intro : _book.intro,
          kind: info.kind.isNotEmpty ? info.kind : _book.kind,
          lastChapter: info.lastChapter.isNotEmpty
              ? info.lastChapter
              : _book.lastChapter,
          wordCount: info.wordCount.isNotEmpty
              ? info.wordCount
              : _book.wordCount,
          bookUrl: info.bookUrl.isNotEmpty ? info.bookUrl : _book.bookUrl,
          tocUrl: info.tocUrl.isNotEmpty ? info.tocUrl : _book.tocUrl,
          group: _book.group,
          localPath: _book.localPath,
          localType: _book.localType,
          chapterIndex: _book.chapterIndex,
          chapterOffset: _book.chapterOffset,
          lastReadTitle: _book.lastReadTitle,
          knownChapterCount: _book.knownChapterCount,
          hasUpdate: _book.hasUpdate,
          addedAt: _book.addedAt,
          updatedAt: _book.updatedAt,
        );
      });
      if (_onShelf) store.updateBook(_book);
    } catch (_) {
      // 此前 catch 后无 mounted 检查直接 _loadToc()，
      // 用户在 bookInfo 期间退出详情页 -> setState after dispose 闪退。
      if (!mounted) return;
    }
    if (!mounted) return;
    await _loadToc();
  }

  Future<void> _loadToc() async {
    if (_isLocal || !mounted) return;
    final seq = ++_tocSeq;
    final bookId = _book.id;
    setState(() {
      _loadingToc = true;
      _tocError = null;
    });
    try {
      final toc = await _engine.toc(_book);
      // 换源/重试后旧目录不能覆盖新书的目录。
      if (!mounted || seq != _tocSeq || bookId != _book.id) return;
      setState(() {
        _toc = toc;
        _loadingToc = false;
      });
    } catch (error) {
      if (!mounted || seq != _tocSeq || bookId != _book.id) return;
      setState(() {
        _loadingToc = false;
        _tocError = '$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        return Scaffold(
          appBar: AppBar(title: Text(zh('书籍详情'))),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  NovelCover(book: _book, width: 104, height: 140, radius: 12),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          zhContent(_book.name),
                          style: const TextStyle(
                            fontSize: 21,
                            fontWeight: FontWeight.w800,
                            height: 1.25,
                          ),
                        ),
                        const SizedBox(height: 8),
                        if (_book.author.isNotEmpty)
                          _metaRow(context, '作者', _book.author),
                        _metaRow(
                          context,
                          '来源',
                          _isLocal
                              ? '本地导入'
                              : (_book.sourceName.isEmpty
                                    ? '未知书源'
                                    : _book.sourceName),
                        ),
                        if (_book.kind.isNotEmpty)
                          _metaRow(context, '分类', _book.kind),
                        if ('${_book.wordCount}'.isNotEmpty &&
                            '${_book.wordCount}' != '0')
                          _metaRow(context, '字数', '${_book.wordCount}'),
                        if (_book.lastChapter.isNotEmpty)
                          _metaRow(context, '最新章节', _book.lastChapter),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _startReading,
                      icon: const Icon(Icons.menu_book_rounded),
                      label: Text(zh('开始阅读')),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: _toggleShelf,
                      icon: Icon(
                        _onShelf
                            ? Icons.bookmark_rounded
                            : Icons.bookmark_border_rounded,
                      ),
                      label: Text(zh(_onShelf ? '已在书架' : '加入书架')),
                    ),
                  ),
                  if (!_isLocal) ...[
                    const SizedBox(width: 10),
                    OutlinedButton.icon(
                      onPressed: _changeSource,
                      icon: const Icon(Icons.swap_horiz_rounded),
                      label: Text(zh('换源')),
                    ),
                  ],
                ],
              ),
              if (_book.intro.isNotEmpty) ...[
                const SizedBox(height: 20),
                Text(
                  zh('简介'),
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  zhContent(_capText(_book.intro)),
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.6,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              if (!_isLocal) ...[
                const SizedBox(height: 20),
                Row(
                  children: [
                    Text(
                      zh('目录预览'),
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (_toc.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      Text(
                        zh('共 ${_toc.length} 章'),
                        style: TextStyle(
                          fontSize: 12,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 8),
                if (_loadingToc)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 24),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (_tocError != null)
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.cloud_off_outlined),
                      title: Text(zh('目录加载失败')),
                      subtitle: Text(_tocError!),
                      trailing: TextButton(
                        onPressed: _loadToc,
                        child: Text(zh('重试')),
                      ),
                    ),
                  )
                else if (_toc.isEmpty)
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.list_alt_outlined),
                      title: Text(zh('暂无目录')),
                    ),
                  )
                else
                  Card(
                    child: SizedBox(
                      height: 520,
                      child: ListView.separated(
                        itemCount: _toc.length,
                        separatorBuilder: (context, index) =>
                            const Divider(height: 1, indent: 16),
                        itemBuilder: (context, i) {
                          if (i < 0 || i >= _toc.length) {
                            return const SizedBox.shrink();
                          }
                          return ListTile(
                            dense: true,
                            title: Text(
                              zhContent(_toc[i].title),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: i == _book.chapterIndex
                                ? Icon(
                                    Icons.bookmark_rounded,
                                    size: 18,
                                    color: theme.colorScheme.primary,
                                  )
                                : null,
                            onTap: () => _readChapter(i),
                          );
                        },
                      ),
                    ),
                  ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _metaRow(BuildContext context, String label, String value) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '${zh(label)}：',
              style: TextStyle(
                fontSize: 13,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            TextSpan(
              text: zhContent(value),
              style: const TextStyle(fontSize: 13),
            ),
          ],
        ),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }

  void _startReading() {
    if (!mounted) return;
    if (!_onShelf) store.addToShelf(_book);
    _openReader(context, store, _book);
  }

  Future<void> _toggleShelf() async {
    if (!_onShelf) {
      store.addToShelf(_book);
      _toast(context, '已加入书架');
      return;
    }
    final confirmed = await _confirmDialog(
      context,
      title: '移出书架？',
      message: _book.name,
      confirmLabel: '移出',
    );
    if (!confirmed || !mounted) return;
    store.removeFromShelf(_book.id);
    if (mounted) _toast(context, '已移出书架');
  }

  /// 点目录某章：阅读器只收 book，先把进度写到该章再打开。
  void _readChapter(int index) {
    // 目录重载缩短后旧 tap 闭包的 index 不能越界。
    if (!mounted || index < 0 || index >= _toc.length) return;
    if (!_onShelf) store.addToShelf(_book);
    store.updateProgress(_book.id, index, 0, _toc[index].title);
    var updated = store.bookById(_book.id) ?? _book;
    if (updated.hasUpdate) {
      updated = updated.copyWith(hasUpdate: false);
      store.updateBook(updated);
    }
    if (!mounted) return;
    setState(() => _book = updated);
    _openReader(context, store, updated);
  }

  /// 换源：多源搜同书名，点选后替换来源字段，保留阅读进度。
  Future<void> _changeSource() async {
    if (!mounted || _changingSource) return;
    _changingSource = true;
    // 竞态根源：barrierDismissible 只挡点外部，系统返回键仍能关掉
    // 这个 loading 弹窗；此前搜索回来无条件 Navigator.pop()，
    // 弹窗已被关时 pop 掉的是详情页本身（像闪退），随后还在
    // 已退出的 context 上弹选源表。用 dialogOpen 跟踪弹窗是否
    // 还在，只关自己那个弹窗。
    var dialogOpen = true;
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          content: Row(
            children: [
              const CircularProgressIndicator(),
              const SizedBox(width: 16),
              Text(zh('正在其他书源搜索…')),
            ],
          ),
        ),
      ).then((_) => dialogOpen = false, onError: (Object _) => dialogOpen = false),
    );
    void closeDialog() {
      if (dialogOpen && mounted) {
        dialogOpen = false;
        Navigator.of(context).pop();
      }
    }

    List<NovelBook> results;
    try {
      results = await _engine.searchAll(_book.name);
    } catch (error) {
      _changingSource = false;
      if (!mounted) return;
      closeDialog();
      _toast(context, '换源搜索失败：$error');
      return;
    }
    if (!mounted) {
      _changingSource = false;
      return;
    }
    final wasOpen = dialogOpen;
    closeDialog();
    _changingSource = false;
    // 用户已用返回键关掉 loading 弹窗 = 取消换源，不再弹选源表，
    // 更不能 pop 详情页。
    if (!wasOpen) return;
    final candidates = results
        .where((book) => book.sourceId != _book.sourceId)
        .toList();
    if (candidates.isEmpty) {
      _toast(context, '其他书源没有搜到这本书');
      return;
    }
    final picked = await showModalBottomSheet<NovelBook>(
      context: context,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.7,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                title: Text(
                  zh('选择书源'),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text(zh('共 ${candidates.length} 个来源')),
              ),
              const Divider(height: 1),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: candidates.length,
                  itemBuilder: (context, index) {
                    final candidate = candidates[index];
                    return ListTile(
                      leading: NovelCover(
                        book: candidate,
                        width: 40,
                        height: 54,
                        showTitleOnPlaceholder: false,
                      ),
                      title: Text(
                        zhContent(
                          candidate.sourceName.isEmpty
                              ? candidate.name
                              : candidate.sourceName,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        zhContent(
                          [
                            if (candidate.author.isNotEmpty)
                              candidate.author,
                            if (candidate.lastChapter.isNotEmpty)
                              '最新：${candidate.lastChapter}',
                          ].join(' · '),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => Navigator.of(context).pop(candidate),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (picked == null || !mounted) return;
    final wasOnShelf = _onShelf;
    final oldId = _book.id;
    setState(() {
      // copyWith 不带 id/sourceId，手动拼新源的书，保留进度/分组；
      // id 按 sourceId|bookUrl 重新生成。
      _book = NovelBook(
        id: NovelBook.makeId(
          sourceId: picked.sourceId,
          bookUrl: picked.bookUrl,
        ),
        sourceId: picked.sourceId,
        sourceName: picked.sourceName,
        name: _book.name,
        author: _book.author.isNotEmpty ? _book.author : picked.author,
        cover: picked.cover.isNotEmpty ? picked.cover : _book.cover,
        intro: picked.intro.isNotEmpty ? picked.intro : _book.intro,
        kind: _book.kind,
        lastChapter: picked.lastChapter.isNotEmpty
            ? picked.lastChapter
            : _book.lastChapter,
        wordCount: _book.wordCount,
        bookUrl: picked.bookUrl,
        tocUrl: picked.tocUrl,
        group: _book.group,
        chapterIndex: _book.chapterIndex,
        chapterOffset: _book.chapterOffset,
        lastReadTitle: _book.lastReadTitle,
        knownChapterCount: _book.knownChapterCount,
        hasUpdate: false,
        addedAt: _book.addedAt,
        updatedAt: _book.updatedAt,
      );
      _toc = [];
    });
    if (wasOnShelf) {
      store.removeFromShelf(oldId);
      store.addToShelf(_book);
    }
    _toast(context, '已换源到 ${picked.sourceName}');
    unawaited(_loadToc());
  }
}

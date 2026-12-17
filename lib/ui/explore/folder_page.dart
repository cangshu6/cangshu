import 'dart:async';

import 'package:flutter/material.dart';

import '../../core_bridge.dart';
import '../../drama_feed.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../zh_script.dart';
import '../app_scope.dart';
import '../shell/app_shell.dart';
import '../widgets/catalog_display_toggle.dart';
import '../widgets/drama_grid.dart';
import '../widgets/drama_open.dart';
import '../widgets/follow_button.dart';
import '../detail/detail_page.dart';
import '../widgets/status_view.dart';

/// 文件夾目錄頁：模組目錄項目帶 `folder: true` 時，撳入開呢頁
/// （唔入詳情頁）。以特殊篩選鍵 `folder` 經 catalogPage 第三
/// 參數 opts.folder 向模組攞該文件夾入面嘅內容；`folder` 係導航
/// 鍵而唔係用戶篩選選擇，所以唔經過篩選把關（本機側載模組鑽入
/// 都要行得通，核心側同樣只保留呢個鍵）。
///
/// 文件夾 id 慣例：目錄項目 sourceId 係 "folder:<id>"，呢度剝走
/// 前綴傳 id 俾模組。撳入子文件夾時再開一頁 FolderPage，返回
/// 逐層返上一層。冇分類（例如搜尋結果）時唔入呢頁，呼叫方照舊
/// 開文件夾詳情頁（模組詳情頁列出入面檔案做集數）。
class FolderPage extends StatefulWidget {
  const FolderPage({
    super.key,
    required this.store,
    required this.source,
    required this.category,
    required this.folder,
  });
  final LocalStore store;
  final SourceSite source;
  final CatalogCategory category;
  final Drama folder;

  @override
  State<FolderPage> createState() => _FolderPageState();
}

class _FolderPageState extends State<FolderPage> {
  late final AppRepository _repository;
  late final DramaFeed _feed;
  bool _started = false;

  /// 目錄項目 sourceId "folder:<id>" 剝走前綴；冇前綴就照用。
  static String folderIdOf(Drama drama) {
    final sourceId = drama.sourceId;
    const prefix = 'folder:';
    return sourceId.startsWith(prefix)
        ? sourceId.substring(prefix.length)
        : sourceId;
  }

  @override
  void initState() {
    super.initState();
    // 顯示方式切換要即時重繪本頁（LocalStore 通知）。
    widget.store.addListener(_onStore);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _repository = AppScope.of(context).repository;
    final folderId = folderIdOf(widget.folder);
    _feed = DramaFeed(
      load: (page, force) => _repository.catalog(
        widget.source.id,
        category: widget.category.id,
        page: page,
        force: force,
        filters: {'folder': folderId},
      ),
    )..addListener(_onFeed);
    unawaited(_feed.reload());
  }

  void _onStore() {
    if (mounted) setState(() {});
  }

  void _onFeed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.store.removeListener(_onStore);
    if (_started) {
      _feed
        ..removeListener(_onFeed)
        ..dispose();
    }
    super.dispose();
  }

  void _open(Drama drama) {
    if (openFolderIfMarked(
      context,
      widget.store,
      widget.source,
      widget.category,
      drama,
    )) {
      return;
    }
    if (openDramaSearchIfMarked(context, widget.store, drama) != null) return;
    openPage<void>(
      context,
      (_) => DetailPage(
        store: widget.store,
        drama: drama,
        coverAspect: widget.store.coverCardAspectFor(
          widget.source.id,
          widget.category.id,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(zhContent(widget.folder.title)),
        actions: [
          CatalogDisplayToggle(
            value: widget.store.catalogDisplayMode,
            onChanged: (mode) => unawaited(
              widget.store
                  .setCatalogDisplayMode(mode)
                  .catchError((Object _) {}),
            ),
          ),
        ],
      ),
      body: _body(context),
    );
  }

  Widget _body(BuildContext context) {
    if (_feed.items.isEmpty) {
      if (_feed.loading) {
        return const StatusView.loading();
      }
      if (_feed.error.isNotEmpty) {
        return StatusView(
          title: zh('加载失败'),
          message: _feed.error,
          icon: Icons.cloud_off_rounded,
          action: zh('重试'),
          onAction: () => _feed.reload(force: true),
        );
      }
      return StatusView(
        title: zh('文件夹是空的'),
        message: zh('可以重试加载，或返回上一层。'),
        icon: Icons.folder_off_outlined,
        action: zh('重试'),
        onAction: () => _feed.reload(force: true),
      );
    }
    final television = AppScope.of(context).television;
    const inset = 16.0;
    return LayoutBuilder(
      builder: (context, constraints) => AutoLoadMore(
        feed: _feed,
        child: CustomScrollView(
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                inset,
                television ? 16 : 8,
                inset,
                0,
              ),
              sliver: DramaSliverGrid(
                width: constraints.maxWidth - inset * 2,
                items: _feed.items,
                coverAspect: widget.store.coverCardAspectFor(
                  widget.source.id,
                  widget.category.id,
                ),
                displayMode: widget.store.catalogDisplayMode,
                autofocus: television,
                onOpen: (_, drama) => _open(drama),
                onMore: (drama) => quickFollow(context, widget.store, drama),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                inset,
                8,
                inset,
                television ? 27 : 16,
              ),
              sliver: SliverToBoxAdapter(child: FeedFooter(feed: _feed)),
            ),
          ],
        ),
      ),
    );
  }
}

/// 撳入文件夾項目時開文件夾目錄頁（回 true）；唔係文件夾、或冇
/// 分類（例如搜尋結果冇分類）時回 false，呼叫方照舊開詳情頁。
bool openFolderIfMarked(
  BuildContext context,
  LocalStore store,
  SourceSite source,
  CatalogCategory? category,
  Drama drama,
) {
  if (!drama.folder || category == null || category.id.isEmpty) return false;
  openPage<void>(
    context,
    (_) => FolderPage(
      store: store,
      source: source,
      category: category,
      folder: drama,
    ),
  );
  return true;
}

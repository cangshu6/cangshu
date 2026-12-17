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
import '../widgets/status_view.dart';
import 'detail_page.dart';

/// 演員作品目錄：模組 detail() 的 cast 帶 actor 參照時，撳演員
/// 開呢頁，以特殊分類 "actor:<actor>" 向該模組 catalogPage 攞
/// 該演員主演作品（模組須認得呢個前綴）。冇 actor 嘅 cast 唔入
/// 呢頁，照舊以名搜尋。
class ActorCatalogPage extends StatefulWidget {
  const ActorCatalogPage({
    super.key,
    required this.store,
    required this.source,
    required this.actorRef,
    required this.actorName,
  });
  final LocalStore store;
  final SourceSite source;
  final String actorRef;
  final String actorName;

  @override
  State<ActorCatalogPage> createState() => _ActorCatalogPageState();
}

class _ActorCatalogPageState extends State<ActorCatalogPage> {
  late final AppRepository _repository;
  late final DramaFeed _feed;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_onStore);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _repository = AppScope.of(context).repository;
    _feed = DramaFeed(
      load: (page, force) => _repository.catalog(
        widget.source.id,
        category: 'actor:${widget.actorRef}',
        page: page,
        force: force,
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
    if (openDramaSearchIfMarked(context, widget.store, drama) != null) return;
    openPage<void>(
      context,
      (_) => DetailPage(
        store: widget.store,
        drama: drama,
        coverAspect: widget.store.coverCardAspectSearch,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final name = zhContent(widget.actorName);
    return Scaffold(
      appBar: AppBar(
        title: Text(name),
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
        title: zh('暂无作品'),
        message: zh('可以重试加载，或返回上一页。'),
        icon: Icons.movie_filter_outlined,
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
                coverAspect: widget.store.coverCardAspectSearch,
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

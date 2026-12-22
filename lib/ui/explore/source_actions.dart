import 'package:flutter/material.dart';

import '../../local_store.dart';
import '../../maccms_sources.dart';
import '../../models.dart';
import '../../onboarding_state.dart';
import '../../store_gate.dart';
import '../../zh_script.dart';
import '../app_scope.dart';
import '../onboarding/sponsor_gate_intro.dart';
import '../redeem_dialog.dart';
import '../search/search_page.dart';
import '../modules/modules_page.dart';
import '../shell/app_shell.dart';
import '../widgets/choice_panel.dart';

List<ChoiceGroup<String>> sourceGroups(
  List<SourceSite> sources, {
  bool showAdult = true,
}) {
  final normal = <ChoiceOption<String>>[];
  final adult = <ChoiceOption<String>>[];
  final comic = <ChoiceOption<String>>[];
  final image = <ChoiceOption<String>>[];
  final novel = <ChoiceOption<String>>[];
  final shortDrama = <ChoiceOption<String>>[];
  for (final source in sources) {
    if (!showAdult && source.adult) continue;
    final option = ChoiceOption(source.id, zhContent(source.displayName));
    if (source.novel) {
      novel.add(option);
    } else if (source.image) {
      image.add(option);
    } else if (source.comic) {
      comic.add(option);
    } else if (source.shortDrama) {
      shortDrama.add(option);
    } else if (source.adult) {
      adult.add(option);
    } else {
      normal.add(option);
    }
  }
  return [
    if (normal.isNotEmpty) ChoiceGroup(zh('正常影视'), normal),
    if (adult.isNotEmpty) ChoiceGroup(zh('限制级'), adult),
    if (comic.isNotEmpty) ChoiceGroup(zh('漫画'), comic),
    if (image.isNotEmpty) ChoiceGroup(zh('图片'), image),
    if (novel.isNotEmpty) ChoiceGroup(zh('小说'), novel),
    if (shortDrama.isNotEmpty) ChoiceGroup(zh('短剧'), shortDrama),
  ];
}

Future<void> pickSource(
  BuildContext anchor,
  LocalStore store, {
  List<String>? sourceScope,
  String? scopeKey,
}) async {
  final scoped = sourceScope != null && scopeKey != null;
  // 分頁專用範圍（例如影視庫 MacCMS 源）唔喺 exploreSources 入面，
  // 改由全域已開啟清單按範圍篩，唔好用探索頁清單。
  final sources = scoped
      ? [
          for (final site in store.sources)
            if (sourceScope.contains(site.id)) site,
        ]
      : store.exploreSources;
  final current =
      scoped ? store.scopedSource(scopeKey, sourceScope) : store.source;
  final value = await showChoicePanel<String>(
    context: anchor,
    title: '全部站源',
    groups: sourceGroups(
      sources,
      showAdult: store.showAdultContent,
    ),
    selected: current,
    grid: ChoiceGrid.sources,
    searchable: true,
    pinnedValues: store.pinnedSources.toSet(),
    onTogglePin: store.togglePinnedSource,
    // Scoped panels (MacCMS tab) don't reorder: the order is global
    // and a scoped drag would shove the scoped sources to the front
    // of the explore list. Module-scope panels (comic/anime/
    // shortdrama) do reorder: each scope has its own order key,
    // so dragging here only rewrites that sub-app's order.
    onReorder:
        scoped &&
            !const {'comic', 'anime', 'shortdrama'}.contains(scopeKey)
        ? null
        : (orderedIds) async {
            try {
              if (scoped) {
                await store.setSourceOrder(orderedIds, scope: scopeKey);
              } else {
                final seen = orderedIds.toSet();
                final merged = [
                  ...orderedIds,
                  for (final site in SourceSite.allValues)
                    if (!seen.contains(site.id)) site.id,
                ];
                await store.setSourceOrder(merged);
              }
            } catch (_) {}
          },
    action: (
      label: '管理站源',
      icon: Icons.tune_rounded,
      // 仓鼠：导入/管理入口带当前子软件 scope，只进本边
      // （scopeKey 非模块 scope 时 ModulesPage 内回退影视）。
      onPressed: () => openPage<void>(
        anchor,
        (_) => ModulesPage(store: store, scope: scopeKey),
      ),
    ),
  );
  if (value == null || value == current) return;
  // +202 免費名單閘門：未解鎖帳號只用到免費 12 模組，撳入非免費
  // 站源唔開目錄，直接彈提示。呢度係切源唯一入口（探索頁／
  // AppShell／推薦頁都經 pickSource），閘一次覆蓋晒。MacCMS 源
  // 唔經呢度：scoped 影視庫分頁本身就係 MacCMS 源，佢哋有自己
  // 嘅 _macCmsLocked 播放閘門；非 scoped 揀到 MacCMS id 都豁免。
  if (!scoped && !isMacCmsSource(store, value)) {
    final gate = StoreGate(store, AppScope.of(anchor).repository);
    if (!gate.canUseModule(value)) {
      // 先靜默刷新一次權益（啱啱經 bot 兌換／另一部機解鎖嘅情況）。
      await gate.refreshEntitlements();
      if (!anchor.mounted) return;
      if (!gate.canUseModule(value)) {
        if (!gate.loggedIn) {
          // 未登入先請登入（同模組頁下載閘門一致）：贊助碼要登入
          // 先兌換到，登入後再撳一次就會行下面嘅贊助提示。
          // 第一次撞閘先出新手說明（+217），「去登入」引導
          // 登入，唔喺未登入狀態出贊助連結。
          if (!store.coachSeen(CoachTip.sponsorGate)) {
            await showSponsorGateIntroIfNeeded(anchor, store);
          } else {
            await showLoginPromptDialog(anchor, store);
          }
          return;
        }
        final redeemed = await showRedeemDialog(
          anchor,
          store,
          gateIntro: true,
          intro: '此站源不在免费名单内，需赞助后才可使用。兑换成功后，此同步账号在所有设备上都可使用。',
        );
        // 兌換成功就繼續切源；取消／失敗就留喺原本嘅站源。
        if (!redeemed || !anchor.mounted) return;
      }
    }
  }
  try {
    if (scoped) {
      await store.setScopedSource(scopeKey, value);
    } else {
      await store.setSource(value);
    }
  } catch (_) {
    if (!anchor.mounted) return;
    ScaffoldMessenger.maybeOf(
      anchor,
    )?.showSnackBar(SnackBar(content: Text(zh('未能切换站源，请重试'))));
  }
}

Future<void> openSearch(
  BuildContext context,
  LocalStore store,
  SourceSite source, {
  String query = '',
  bool scoped = false,
}) => openPage<void>(
  context,
  (_) => SearchPage(store: store, source: source, query: query, scoped: scoped),
);

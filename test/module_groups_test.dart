import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:duanju_app/ui/modules/module_groups.dart';

ModuleIndexEntry entry(
  String id, {
  bool adult = false,
  bool comic = false,
  bool image = false,
  bool novel = false,
  bool shortDrama = false,
}) => ModuleIndexEntry(
  id: id,
  name: id,
  version: '1.0.0',
  adult: adult,
  comic: comic,
  image: image,
  novel: novel,
  shortDrama: shortDrama,
);

void main() {
  final entries = [
    entry('video-a'),
    entry('video-b'),
    entry('adult-a', adult: true),
    entry('comic-a', comic: true),
    entry('novel-a', novel: true, adult: true),
    entry('short-a', shortDrama: true),
  ];

  test('分組優先序：小說＞漫畫＞短劇＞限制級＞正常影視', () {
    expect(moduleEntryGroup(entry('x', novel: true, comic: true)), 4);
    expect(moduleEntryGroup(entry('x', comic: true, adult: true)), 2);
    expect(moduleEntryGroup(entry('x', shortDrama: true, adult: true)), 5);
    expect(moduleEntryGroup(entry('x', adult: true)), 1);
    expect(moduleEntryGroup(entry('x')), 0);
  });

  test('分類數目跟組次序', () {
    expect(catalogGroupCounts(entries), [2, 1, 1, 0, 1, 1]);
  });

  test('分類同搜尋一齊過濾（AND）', () {
    expect(
      filterCatalogEntries(entries, group: 0, query: '').map((e) => e.id),
      ['video-a', 'video-b'],
    );
    expect(
      filterCatalogEntries(
        entries,
        group: 0,
        query: 'video-b',
      ).map((e) => e.id),
      ['video-b'],
    );
    expect(filterCatalogEntries(entries, group: 2, query: 'video'), isEmpty);
    expect(
      filterCatalogEntries(entries, group: null, query: 'A').length,
      entries.length - 1,
    );
  });

  test('綠色模式隱藏成人模組，不論分組', () {
    // novel-a 係成人小說（分組入小說組），照隱藏。
    expect(
      visibleCatalogEntries(
        entries,
        showAdultContent: false,
      ).map((e) => e.id),
      ['video-a', 'video-b', 'comic-a', 'short-a'],
    );
    expect(
      visibleCatalogEntries(entries, showAdultContent: true).length,
      entries.length,
    );
    // 分類數目跟過濾後清單：限制級組變 0，chip 唔出。
    expect(
      catalogGroupCounts(
        visibleCatalogEntries(entries, showAdultContent: false),
      ),
      [2, 0, 1, 0, 0, 1],
    );
  });

  test('綠色模式已安裝清單隱藏成人模組', () {
    final modules = [
      const SourceModule(id: 'a', name: 'a'),
      const SourceModule(id: 'b', name: 'b', adult: true),
      const SourceModule(id: 'c', name: 'c', adult: true, novel: true),
    ];
    expect(
      visibleInstalledModules(
        modules,
        showAdultContent: false,
      ).map((m) => m.id),
      ['a'],
    );
    expect(
      visibleInstalledModules(modules, showAdultContent: true).length,
      modules.length,
    );
    expect(greenModeHides(showAdultContent: false, adult: true), isTrue);
    expect(greenModeHides(showAdultContent: false, adult: false), isFalse);
    expect(greenModeHides(showAdultContent: true, adult: true), isFalse);
  });
}

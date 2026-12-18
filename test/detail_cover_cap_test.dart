import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/javbus/javbus_pages.dart';
import 'package:duanju_app/ui/widgets/cover_image.dart';

import 'support/fakes.dart';

/// 詳情未返（骨架狀態）：detail 永遠唔完成。
class _PendingRepository extends FakeRepository {
  @override
  Future<DramaDetail> detail(Drama drama, {bool force = false}) =>
      Completer<DramaDetail>().future;
}

void main() {
  // remark 唔係番號（避查圖 backfill）、images 非空（避 5 秒
  // 重試 timer）、cover 空（placeholder，唔掂網絡）。
  Drama work() => const Drama(
    id: 'javbus:1',
    source: 'javbus',
    title: '測試作品',
    remark: '備註',
    images: ['still-1'],
  );

  Future<void> pumpDetail(
    WidgetTester tester,
    FakeRepository repository,
    Size size,
  ) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = await openStore();
    await tester.pumpWidget(
      AppScope(
        repository: repository,
        child: MaterialApp(
          home: JavbusDetailPage(store: store, drama: work()),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('javbus detail cover caps at 640 wide and centers', (
    tester,
  ) async {
    final repository = FakeRepository()
      ..details['javbus:1'] = DramaDetail(work(), const []);
    await pumpDetail(tester, repository, const Size(1280, 800));

    final cover = find.byKey(const ValueKey('javbus-detail-cover'));
    expect(cover, findsOneWidget);
    final size = tester.getSize(cover);
    expect(size.width, closeTo(640, 0.5));
    expect(size.height, closeTo(428.8, 0.5));
    // 置中：封面中心對齊畫面中心。
    expect(tester.getCenter(cover).dx, closeTo(640, 0.5));
  });

  testWidgets('javbus detail cover unchanged on narrow screen', (
    tester,
  ) async {
    final repository = FakeRepository()
      ..details['javbus:1'] = DramaDetail(work(), const []);
    await pumpDetail(tester, repository, const Size(390, 844));

    final cover = find.byKey(const ValueKey('javbus-detail-cover'));
    final size = tester.getSize(cover);
    // ListView 左右 padding 16：390 - 32 = 358 全闊，逐 pixel 不變。
    expect(size.width, closeTo(358, 0.5));
    expect(size.height, closeTo(239.9, 0.5));
  });

  testWidgets('javbus detail skeleton cover caps the same way', (
    tester,
  ) async {
    await pumpDetail(tester, _PendingRepository(), const Size(1280, 800));

    final cover = find.byKey(const ValueKey('javbus-detail-cover'));
    expect(cover, findsOneWidget);
    final size = tester.getSize(cover);
    expect(size.width, closeTo(640, 0.5));
    expect(size.height, closeTo(428.8, 0.5));
    expect(tester.getCenter(cover).dx, closeTo(640, 0.5));
  });

  testWidgets('capped aspect cover caps 16/9 backdrop at 640', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 96),
            child: Column(
              children: [
                CappedAspectCover(
                  coverKey: ValueKey('backdrop'),
                  aspectRatio: 16 / 9,
                  child: ColoredBox(color: Colors.black),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final cover = find.byKey(const ValueKey('backdrop'));
    final size = tester.getSize(cover);
    expect(size.width, closeTo(640, 0.5));
    expect(size.height, closeTo(360, 0.5));
    expect(tester.getCenter(cover).dx, closeTo(640, 0.5));
  });
}

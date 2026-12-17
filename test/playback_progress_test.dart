import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('cross-device playback progress', () {
    WatchEntry entry(DateTime at, {int episode = 3, double position = 754}) =>
        WatchEntry(
          drama: drama('show1'),
          episode: episode,
          position: position,
          duration: 1800,
          updatedAt: at,
        );

    test(
      'phone progress syncs to computer, stale write cannot regress',
      () async {
        final phone = await openStore();
        final computer = await openStore();
        final t2 = DateTime(2026, 12, 17, 20, 0);
        // 手機睇到第 3 集 754 秒
        await phone.saveWatch(entry(t2));
        final items = phone
            .syncSnapshot(syncableSources: {'hongguo'})
            .where((item) => item.collection == 'history')
            .toList();
        expect(items, hasLength(1));
        // 電腦 pull 套用（同 SyncEngine.syncNow 一條路）
        await computer.applySyncItems(items, epoch: computer.profileEpoch);
        final resumed = computer.watched('hongguo:show1');
        expect(resumed, isNotNull);
        expect(resumed!.episode, 3);
        expect(resumed.position, 754);
        expect(resumed.finished, isFalse);
        // 舊裝置遲到寫入（較舊時間戳）唔可以覆蓋
        await computer.saveWatch(
          entry(
            t2.subtract(const Duration(hours: 1)),
            episode: 1,
            position: 10,
          ),
        );
        expect(computer.watched('hongguo:show1')!.episode, 3);
        expect(computer.watched('hongguo:show1')!.position, 754);
        // 較新寫入照常更新（電腦繼續睇）
        await computer.saveWatch(
          entry(t2.add(const Duration(minutes: 5)), position: 900),
        );
        expect(computer.watched('hongguo:show1')!.position, 900);
        // 電腦新進度再同步返手機
        final back = computer
            .syncSnapshot(syncableSources: {'hongguo'})
            .where((item) => item.collection == 'history')
            .toList();
        await phone.applySyncItems(back, epoch: phone.profileEpoch);
        expect(phone.watched('hongguo:show1')!.position, 900);
      },
    );
  });
}

import 'package:duanju_app/module_errors.dart';
import 'package:duanju_app/store_gate.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('key-missing error keeps the login wording when logged out', () {
    expect(
      displayModuleError(
        moduleKeyMissingError,
        loggedIn: false,
        adultUnlocked: false,
      ),
      moduleKeyMissingError,
    );
  });

  test(
    'key-missing error asks for sponsorship when logged in but not unlocked',
    () {
      expect(
        displayModuleError(
          moduleKeyMissingError,
          loggedIn: true,
          adultUnlocked: false,
        ),
        '需要讚助才可以使用',
      );
    },
  );

  test('key-missing error is unchanged for sponsored accounts', () {
    expect(
      displayModuleError(
        moduleKeyMissingError,
        loggedIn: true,
        adultUnlocked: true,
      ),
      moduleKeyMissingError,
    );
  });

  test('other errors pass through unchanged', () {
    expect(
      displayModuleError(
        '模組解密失敗（可能屬於其他帳號或密鑰已更新），請重新下載',
        loggedIn: true,
        adultUnlocked: false,
      ),
      '模組解密失敗（可能屬於其他帳號或密鑰已更新），請重新下載',
    );
  });

  // fix26 第 12 樣：贊助標示按免費名單判斷，唔淨限制級。
  test('sponsor label shows for non-free module when not sponsored', () {
    expect(
      moduleNeedsSponsorLabel(adultUnlocked: false, isFreeModule: false),
      isTrue,
    );
  });

  test('sponsor label hidden for free module when not sponsored', () {
    expect(
      moduleNeedsSponsorLabel(adultUnlocked: false, isFreeModule: true),
      isFalse,
    );
  });

  test('sponsor label hidden for sponsored account', () {
    expect(
      moduleNeedsSponsorLabel(adultUnlocked: true, isFreeModule: false),
      isFalse,
    );
    expect(
      moduleNeedsSponsorLabel(adultUnlocked: true, isFreeModule: true),
      isFalse,
    );
  });

  test('free list fallback covers the 12 free modules only', () {
    // 非限制級非免費（漫畫人）唔喺名單；免費 12 個喺名單，紅果已取消免費、努努影院 nunuyy 入名單。
    expect(StoreGate.isFreeModuleId('manhuaren', const []), isFalse);
    expect(StoreGate.isFreeModuleId('yeguo', const []), isFalse);
    expect(StoreGate.isFreeModuleId('hongguo', const []), isFalse);
    expect(StoreGate.isFreeModuleId('xykk', const []), isTrue);
    expect(StoreGate.isFreeModuleId('baozimh', const []), isTrue);
    expect(StoreGate.isFreeModuleId('nunuyy', const []), isTrue);
    expect(fallbackFreeModuleIds.length, 12);
  });

  test('server free list cache overrides fallback', () {
    expect(StoreGate.isFreeModuleId('manhuaren', const ['manhuaren']), isTrue);
    expect(StoreGate.isFreeModuleId('hongguo', const ['manhuaren']), isFalse);
  });
}

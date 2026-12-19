import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/bridge_restore.dart';

void main() {
  BridgeEnsureAction action({
    bool browserFetch = false,
    bool hasVerifyUrl = false,
    bool authBridge = false,
    bool loginSaved = false,
    bool bridgeRegistered = false,
    bool verifiedFresh = false,
    bool autoVerifyEnabled = true,
    bool persistedBridgeNeeded = false,
  }) => bridgeEnsureAction(
    browserFetch: browserFetch,
    hasVerifyUrl: hasVerifyUrl,
    authBridge: authBridge,
    loginSaved: loginSaved,
    bridgeRegistered: bridgeRegistered,
    verifiedFresh: verifiedFresh,
    autoVerifyEnabled: autoVerifyEnabled,
    persistedBridgeNeeded: persistedBridgeNeeded,
  );

  group('bridgeEnsureAction', () {
    test('重啟後已保存登入橋接模組：verifiedAt 新鮮都靜默恢復', () {
      expect(
        action(
          browserFetch: true,
          authBridge: true,
          loginSaved: true,
          verifiedFresh: true,
        ),
        BridgeEnsureAction.restore,
      );
    });

    test('auth.bridge-only 模組保存過登入：恢復，唔使 browserFetch', () {
      expect(
        action(authBridge: true, loginSaved: true, verifiedFresh: true),
        BridgeEnsureAction.restore,
      );
    });

    test('未保存登入：唔恢復、唔彈嘢', () {
      expect(
        action(authBridge: true, verifiedFresh: true),
        BridgeEnsureAction.none,
      );
      expect(action(authBridge: true), BridgeEnsureAction.none);
    });

    test('橋接已登記：新鮮就乜都唔做', () {
      expect(
        action(
          browserFetch: true,
          authBridge: true,
          loginSaved: true,
          bridgeRegistered: true,
          verifiedFresh: true,
        ),
        BridgeEnsureAction.none,
      );
    });

    test('驗證過期＋自動驗證開：行原有按需驗證', () {
      expect(
        action(browserFetch: true, authBridge: true, loginSaved: true),
        BridgeEnsureAction.verify,
      );
      expect(action(hasVerifyUrl: true), BridgeEnsureAction.verify);
    });

    test('自動驗證關：唔彈驗證，但橋接恢復照做', () {
      expect(
        action(
          browserFetch: true,
          authBridge: true,
          loginSaved: true,
          autoVerifyEnabled: false,
        ),
        BridgeEnsureAction.restore,
      );
      expect(
        action(browserFetch: true, autoVerifyEnabled: false),
        BridgeEnsureAction.none,
      );
    });

    test('browserFetch 新鮮未登記（重啟後 skr 型）：靜默恢復', () {
      expect(
        action(browserFetch: true, hasVerifyUrl: true, verifiedFresh: true),
        BridgeEnsureAction.restore,
      );
    });

    test('browserFetch 新鮮已登記：乜都唔做', () {
      expect(
        action(
          browserFetch: true,
          hasVerifyUrl: true,
          bridgeRegistered: true,
          verifiedFresh: true,
        ),
        BridgeEnsureAction.none,
      );
    });

    test('browserFetch 新鮮未登記＋自動驗證關：恢復照做', () {
      expect(
        action(
          browserFetch: true,
          verifiedFresh: true,
          autoVerifyEnabled: false,
        ),
        BridgeEnsureAction.restore,
      );
    });

    test('browserFetch 未驗過／過期：行原有按需驗證，唔係恢復', () {
      expect(action(browserFetch: true), BridgeEnsureAction.verify);
      expect(
        action(browserFetch: true, autoVerifyEnabled: false),
        BridgeEnsureAction.none,
      );
    });

    test('淨 verifyUrl 新鮮未登記：唔恢復（CF 型直連可用）', () {
      expect(
        action(hasVerifyUrl: true, verifiedFresh: true),
        BridgeEnsureAction.none,
      );
    });

    test('普通模組：乜都唔做', () {
      expect(action(), BridgeEnsureAction.none);
      expect(action(verifiedFresh: true), BridgeEnsureAction.none);
    });
    test('持久需要橋接旗：冇申報 browserFetch 都當 browserFetch 恢復', () {
      // 撞挑戰驗證過、verifiedAt 新鮮、重啟未登記：靜默恢復，
      // 唔受背景自動驗證開關影響。
      expect(
        action(persistedBridgeNeeded: true, verifiedFresh: true),
        BridgeEnsureAction.restore,
      );
      expect(
        action(
          persistedBridgeNeeded: true,
          verifiedFresh: true,
          autoVerifyEnabled: false,
        ),
        BridgeEnsureAction.restore,
      );
    });

    test('持久需要橋接旗：驗證過期行按需驗證，已登記新鮮乜都唔做', () {
      expect(action(persistedBridgeNeeded: true), BridgeEnsureAction.verify);
      expect(
        action(
          persistedBridgeNeeded: true,
          verifiedFresh: true,
          bridgeRegistered: true,
        ),
        BridgeEnsureAction.none,
      );
      // 自動驗證關＋過期：唔彈驗證頁（同 browserFetch 一致）。
      expect(
        action(persistedBridgeNeeded: true, autoVerifyEnabled: false),
        BridgeEnsureAction.none,
      );
    });
  });
  group('verifyJobCovers', () {
    bool covers({
      bool ongoingRestoreOnly = false,
      bool ongoingRegister = false,
      bool restoreOnly = false,
      bool register = false,
    }) => verifyJobCovers(
      ongoingRestoreOnly: ongoingRestoreOnly,
      ongoingRegisterBridgeOnNoChallenge: ongoingRegister,
      restoreOnly: restoreOnly,
      registerBridgeOnNoChallenge: register,
    );

    test('same parameters cover each other', () {
      expect(covers(), isTrue);
      expect(
        covers(
          ongoingRestoreOnly: true,
          ongoingRegister: true,
          restoreOnly: true,
          register: true,
        ),
        isTrue,
      );
    });

    test('restore-only job does not cover a verify request', () {
      // restore job 探到挑戰唔彈頁，verify 請求等完要再評估。
      expect(covers(ongoingRestoreOnly: true), isFalse);
      // 反過來 verify job 覆蓋 restore 請求。
      expect(covers(restoreOnly: true), isTrue);
    });

    test('no-register job does not cover a register request', () {
      expect(covers(register: true), isFalse);
      expect(covers(ongoingRegister: true), isTrue);
      expect(
        covers(
          ongoingRestoreOnly: true,
          ongoingRegister: true,
          restoreOnly: true,
          register: true,
        ),
        isTrue,
      );
      expect(
        covers(ongoingRestoreOnly: true, ongoingRegister: true, register: true),
        isFalse,
      );
    });
  });
}

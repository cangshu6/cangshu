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
  }) => bridgeEnsureAction(
    browserFetch: browserFetch,
    hasVerifyUrl: hasVerifyUrl,
    authBridge: authBridge,
    loginSaved: loginSaved,
    bridgeRegistered: bridgeRegistered,
    verifiedFresh: verifiedFresh,
    autoVerifyEnabled: autoVerifyEnabled,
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

    test('普通模組：乜都唔做', () {
      expect(action(), BridgeEnsureAction.none);
      expect(action(verifiedFresh: true), BridgeEnsureAction.none);
    });
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/webview_bridge.dart';

void main() {
  group('VerifyPageGuard.hasClearance', () {
    test('已知 clearance cookie 精確命中', () {
      expect(VerifyPageGuard.hasClearance('cf_clearance=abc'), isTrue);
      expect(
        VerifyPageGuard.hasClearance('a=1; cdndefend_js_cookie=abc; b=2'),
        isTrue,
      );
      expect(
        VerifyPageGuard.hasClearance('sl-session=x; sl-challenge-jwt=abc'),
        isTrue,
      );
    });

    test('子字串誤中唔算', () {
      expect(VerifyPageGuard.hasClearance('xcf_clearance=abc'), isFalse);
      expect(VerifyPageGuard.hasClearance('cf_clearance_x=abc'), isFalse);
      expect(VerifyPageGuard.hasClearance('note=cf_clearance=abc'), isFalse);
      expect(VerifyPageGuard.hasClearance('xsl-challenge-jwt=abc'), isFalse);
    });

    test('空值唔算，sl-session 唔係 clearance', () {
      expect(VerifyPageGuard.hasClearance('cf_clearance='), isFalse);
      expect(VerifyPageGuard.hasClearance('sl-challenge-jwt=; a=1'), isFalse);
      expect(VerifyPageGuard.hasClearance('sl-challenge-jwt=""'), isFalse);
      expect(VerifyPageGuard.hasClearance('sl-session=abc'), isFalse);
      expect(VerifyPageGuard.hasClearance(''), isFalse);
    });
  });

  group('probe 標記', () {
    test('innerHTML/script 含 sl-challenge/chaitin 標記', () {
      expect(
        VerifyPageGuard.htmlHasChallengeMarker(
          '<script src="https://waf-ce.chaitin.cn/release/js/fp.js"></script>',
        ),
        isTrue,
      );
      expect(
        VerifyPageGuard.htmlHasChallengeMarker('<div class="sl-challenge">'),
        isTrue,
      );
      expect(
        VerifyPageGuard.htmlHasChallengeMarker('<html>real content</html>'),
        isFalse,
      );
    });

    test('probe script 睇 script/iframe src 同 innerHTML', () {
      const script = VerifyPageGuard.challengeProbeScript;
      expect(script, contains('script[src*="chaitin"]'));
      expect(script, contains('iframe[src*="sl-challenge"]'));
      expect(script, contains('innerHTML'));
      expect(script, contains('sl-challenge|chaitin'));
    });

    test('SafeLine 挑戰基建 host 放行清單有精確 host', () {
      expect(
        VerifyPageGuard.challengeInfraHosts,
        contains('challenge.rivers.chaitin.cn'),
      );
      expect(
        VerifyPageGuard.challengeInfraHosts,
        isNot(contains('*.chaitin.cn')),
      );
      expect(VerifyPageGuard.clearanceCookies, contains('sl-challenge-jwt'));
    });
  });

  group('WebViewBridge.isChallengeError', () {
    test('ASCII 標記同產品名', () {
      expect(
        WebViewBridge.isChallengeError(
          'example.com HTTP 403：站点要求浏览器验证 (WAF_CHALLENGE)',
        ),
        isTrue,
      );
      expect(WebViewBridge.isChallengeError('SafeLine 人机验证'), isTrue);
      expect(WebViewBridge.isChallengeError('chaitin challenge'), isTrue);
      expect(WebViewBridge.isChallengeError('CF_CHALLENGE'), isTrue);
      expect(WebViewBridge.isChallengeError('Just a moment...'), isTrue);
    });

    test('468 裸碼當挑戰，其他數字唔誤中', () {
      expect(WebViewBridge.isChallengeError('example.com HTTP 468'), isTrue);
      expect(WebViewBridge.isChallengeError('HTTP 468，请在 60 秒后重试'), isTrue);
      expect(WebViewBridge.isChallengeError('example.com HTTP 404'), isFalse);
      expect(WebViewBridge.isChallengeError('id 14680 not found'), isFalse);
      expect(WebViewBridge.isChallengeError('connection timeout'), isFalse);
    });
  });
}

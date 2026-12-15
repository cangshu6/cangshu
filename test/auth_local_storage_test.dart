import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/auth_local_storage.dart';
import 'package:duanju_app/models.dart';

void main() {
  group('auth.localStorage 申報解析', () {
    test('只認字串、去空白、去重、丟空值', () {
      expect(
        ModuleAuth.localStorageKeysFromJson([
          ' token ',
          'token',
          '',
          42,
          null,
          'refreshToken',
        ]),
        ['token', 'refreshToken'],
      );
    });

    test('未申報／格式錯回空清單，行為不變', () {
      expect(ModuleAuth.localStorageKeysFromJson(null), isEmpty);
      expect(ModuleAuth.localStorageKeysFromJson('token'), isEmpty);
      final auth = ModuleAuth.fromJson({
        'type': 'browser',
        'url': 'https://example.com/login',
      });
      expect(auth.localStorageKeys, isEmpty);
    });

    test('申報經 ModuleAuth.fromJson 讀入', () {
      final auth = ModuleAuth.fromJson({
        'type': 'browser',
        'url': 'https://example.com/login',
        'bridge': true,
        'localStorage': ['token'],
      });
      expect(auth.localStorageKeys, ['token']);
    });

    test('最多 16 個、單 key 最長 128 字元', () {
      final many = [for (var i = 0; i < 30; i++) 'k$i', 'x' * 129];
      final keys = ModuleAuth.localStorageKeysFromJson(many);
      expect(keys.length, 16);
      expect(keys.contains('x' * 129), isFalse);
    });
  });

  group('擷取 script', () {
    test('key 以 JSON 編碼嵌入，不會跳出字串', () {
      final script = localStorageCaptureScript(['to"ken', "a'b"]);
      expect(script, contains(jsonEncode(['to"ken', "a'b"])));
      expect(script, contains('localStorage.getItem'));
    });

    test('清除 script 刪申報 key', () {
      final script = localStorageClearScript(['token']);
      expect(script, contains('localStorage.removeItem'));
      expect(script, contains(jsonEncode(['token'])));
    });
  });

  group('擷取結果解碼', () {
    test('JSON 字串只保留申報 key 的非空值', () {
      expect(
        decodeLocalStorageCapture(
          '{"token":"abc","other":"x","refreshToken":""}',
          ['token', 'refreshToken'],
        ),
        {'token': 'abc'},
      );
    });

    test('帶引號的 JSON 字串與 Map 都解到', () {
      expect(
        decodeLocalStorageCapture('"{\\"token\\":\\"abc\\"}"', ['token']),
        {'token': 'abc'},
      );
      expect(
        decodeLocalStorageCapture({'token': 'abc', 'n': 1}, ['token', 'n']),
        {'token': 'abc'},
      );
    });

    test('冇 key／解不到回空 map，不阻保存', () {
      expect(decodeLocalStorageCapture('{}', ['token']), isEmpty);
      expect(decodeLocalStorageCapture(null, ['token']), isEmpty);
      expect(decodeLocalStorageCapture('not json', ['token']), isEmpty);
      expect(decodeLocalStorageCapture(42, ['token']), isEmpty);
    });
  });

  group('fix17 cookie 擷取合併', () {
    test('擷取 URL 次序：當前頁優先最高，根路徑唔覆蓋', () {
      expect(
        cookieCaptureUrls('https://javdb.com/login', 'https://javdb.com/'),
        ['https://javdb.com/login', 'https://javdb.com/'],
      );
      expect(
        cookieCaptureUrls(
          'https://javdb.com/login',
          'https://javdb.com/users/me',
        ),
        [
          'https://javdb.com/login',
          'https://javdb.com/',
          'https://javdb.com/users/me',
        ],
      );
      expect(cookieCaptureUrls('https://javdb.com/login', null), [
        'https://javdb.com/',
        'https://javdb.com/login',
      ]);
    });

    test('合併：jar 嘅 HttpOnly session 覆蓋 document.cookie', () {
      // document.cookie 攞唔到 HttpOnly session，只有
      // locale；jar 嗰份有 session，同名以 jar 為準。
      expect(
        mergeCookieHeaders([
          'locale=zh; _jdb_session=anon',
          'locale=zh-TW',
          '_jdb_session=logged-in; cf_clearance=abc=def',
        ]),
        'locale=zh-TW; _jdb_session=logged-in; cf_clearance=abc=def',
      );
      expect(mergeCookieHeaders(['', 'bad', '=x', 'a=1']), 'a=1');
      expect(mergeCookieHeaders(const []), '');
    });
  });
}

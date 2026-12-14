import 'package:duanju_app/ui/windows_update_helper.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('helper args are built in the order the native parser expects', () {
    final args = windowsUpdateHelperArgs(
      setupPath: r'C:\Users\Test\AppData\Local\Temp\hopeapp-1.1.0-setup.exe',
      appPid: 4242,
      currentExe: r'C:\Users\Test\AppData\Local\Programs\com.hopeapp.app\hopeapp.exe',
      logPath: r'C:\Users\Test\AppData\Local\Temp\hopeapp-update.log',
      readyPath: r'C:\Users\Test\AppData\Local\Temp\hopeapp-update-abc123.ready',
      nonce: 'abc123',
    );
    expect(args, [
      '--hopeapp-update-helper',
      '--setup',
      r'C:\Users\Test\AppData\Local\Temp\hopeapp-1.1.0-setup.exe',
      '--app-pid',
      '4242',
      '--current-exe',
      r'C:\Users\Test\AppData\Local\Programs\com.hopeapp.app\hopeapp.exe',
      '--log',
      r'C:\Users\Test\AppData\Local\Temp\hopeapp-update.log',
      '--ready',
      r'C:\Users\Test\AppData\Local\Temp\hopeapp-update-abc123.ready',
      '--nonce',
      'abc123',
    ]);
  });

  test('ready file name carries the nonce', () {
    expect(windowsUpdateReadyFileName('abc123'), 'hopeapp-update-abc123.ready');
  });

  test('ready validation accepts only this attempt\'s nonce', () {
    // Helper writes "<nonce>\n<helperPid>\n".
    expect(isWindowsUpdateReady('abc123\n9876\n', 'abc123'), isTrue);
    // Stale ready file from another attempt.
    expect(isWindowsUpdateReady('other999\n9876\n', 'abc123'), isFalse);
    // Missing or unreadable file.
    expect(isWindowsUpdateReady(null, 'abc123'), isFalse);
    // Empty file (created but not yet written).
    expect(isWindowsUpdateReady('', 'abc123'), isFalse);
    // An empty nonce must never count as ready.
    expect(isWindowsUpdateReady('abc123\n9876\n', ''), isFalse);
  });

  test('nonce is 32 lowercase hex characters and fresh per call', () {
    final first = newWindowsUpdateNonce();
    final second = newWindowsUpdateNonce();
    expect(first, matches(RegExp(r'^[0-9a-f]{32}$')));
    expect(second, matches(RegExp(r'^[0-9a-f]{32}$')));
    expect(first, isNot(second));
  });
}

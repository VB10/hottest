import 'dart:io';

import 'package:hottest/src/cli/update.dart';
import 'package:test/test.dart';

void main() {
  test('the version of a release comes from the tag github.com redirects to', () {
    expect(versionFromTagUrl('https://github.com/passsy/hottest/releases/tag/v0.2.0'), '0.2.0');
    expect(versionFromTagUrl('https://github.com/passsy/hottest/releases/tag/1.10.3'), '1.10.3');
    expect(versionFromTagUrl('https://github.com/passsy/hottest/releases'), isNull);
    expect(versionFromTagUrl('https://github.com/passsy/hottest/releases/tag/v0.2.0-dev.1'), isNull);
    expect(versionFromTagUrl(null), isNull);
  });

  test('a version is newer by its first part that differs, as a number', () {
    expect(isNewer('0.2.0', '0.1.0'), isTrue);
    expect(isNewer('0.10.0', '0.9.9'), isTrue);
    expect(isNewer('1.0.0', '0.99.99'), isTrue);
    expect(isNewer('0.1.1', '0.1.0'), isTrue);
    expect(isNewer('0.1.0', '0.1.0'), isFalse);
    expect(isNewer('0.1.0', '0.2.0'), isFalse);
  });

  test('a prerelease counts as its version', () {
    expect(isNewer('0.2.0', '0.2.0-dev.1'), isFalse);
    expect(isNewer('0.3.0', '0.2.0-dev.1'), isTrue);
  });

  test('a newer release found earlier is mentioned once a day', () {
    final dir = Directory.systemTemp.createTempSync('hottest_update_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/update_check');
    final now = DateTime.now().millisecondsSinceEpoch;

    file.writeAsStringSync('$now 999.0.0 0');
    expect(UpdateCheck.load(file).takeNotice(), contains('hottest 999.0.0 is available'));
    expect(UpdateCheck.load(file).takeNotice(), isNull);

    final aDayAgo = now - const Duration(days: 1, minutes: 1).inMilliseconds;
    file.writeAsStringSync('$now 999.0.0 $aDayAgo');
    expect(UpdateCheck.load(file).takeNotice(), isNotNull);
  });

  test('nothing to say without a newer release, or with a broken file', () {
    final dir = Directory.systemTemp.createTempSync('hottest_update_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/update_check');

    expect(UpdateCheck.load(file).takeNotice(), isNull);
    file.writeAsStringSync('0 0.0.1 0');
    expect(UpdateCheck.load(file).takeNotice(), isNull);
    file.writeAsStringSync('0 - 0');
    expect(UpdateCheck.load(file).takeNotice(), isNull);
    file.writeAsStringSync('garbage');
    expect(UpdateCheck.load(file).takeNotice(), isNull);
  });
}

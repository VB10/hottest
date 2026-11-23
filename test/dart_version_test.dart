import 'package:shuttle/src/dart_version.dart';
import 'package:test/test.dart';

void main() {
  test('compares major, minor and patch', () {
    expect(isNewerDart('3.14.0', '3.12.0'), isTrue);
    expect(isNewerDart('3.12.1', '3.12.0'), isTrue);
    expect(isNewerDart('4.0.0', '3.99.9'), isTrue);
    expect(isNewerDart('3.12.0', '3.12.0'), isFalse);
    expect(isNewerDart('3.3.0', '3.12.0'), isFalse);
  });

  test('ignores pre-release and build suffixes', () {
    expect(isNewerDart('3.14.0-294.0.dev', '3.12.0'), isTrue);
    expect(isNewerDart('3.12.0-1.0.dev', '3.12.0'), isFalse);
    expect(isNewerDart('3.14.0 (stable) (Wed Nov 4)', '3.13.5'), isTrue);
  });
}

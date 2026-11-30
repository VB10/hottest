import 'package:test/test.dart';

import '../tool/analysis_helper.dart';

const _before = '''
const topConst = 1;
final topFinal = 1;
var topVar = 1;
int? uninitialized;

class Holder {
  static const staticConst = 1;
  static final staticFinal = 1;
  final instanceField = 1;

  void method() {
    final local = 1;
  }
}

enum Mode { a; static final fallback = a; }

mixin Mixed { static var counter = 0; }

extension Extended on int { static final zero = 0; }

extension type Meters(int value) { static final one = Meters(1); }
''';

void main() {
  test('keeps non-constant top-level and static initializers by name', () {
    expect(retainedInitializers(_before), {
      'topFinal': '1',
      'topVar': '1',
      'Holder.staticFinal': '1',
      'Mode.fallback': 'a',
      'Mixed.counter': '0',
      'Extended.zero': '0',
      'Meters.one': 'Meters(1)',
    });
  });

  test('a changed const, instance field or local reloads', () {
    final after = _before
        .replaceFirst('topConst = 1', 'topConst = 2')
        .replaceFirst('staticConst = 1', 'staticConst = 2')
        .replaceFirst('instanceField = 1', 'instanceField = 2')
        .replaceFirst('local = 1', 'local = 2');
    expect(changedInitializers(before: _before, after: after), isEmpty);
  });

  test('a changed final or var initializer does not reload', () {
    final after = _before.replaceFirst('topFinal = 1', 'topFinal = 2').replaceFirst('counter = 0', 'counter = 1');
    expect(changedInitializers(before: _before, after: after), ['topFinal', 'Mixed.counter']);
  });

  test('formatting and comments do not count as a change', () {
    final after = _before.replaceFirst('final topFinal = 1;', 'final topFinal =\n    // one\n    1;');
    expect(changedInitializers(before: _before, after: after), isEmpty);
  });

  test('a new variable reloads, it is initialized on first read', () {
    expect(changedInitializers(before: _before, after: '$_before\nfinal added = 1;'), isEmpty);
  });

  test('without the previous content every initializer may have changed', () {
    expect(changedInitializers(before: null, after: 'final a = 1;\nconst b = 2;'), ['a']);
  });

  test('tells whether a file parses', () {
    expect(parses(_before), isTrue);
    expect(parses('final a = ;'), isFalse);
  });
}

import 'package:hottest/src/test_on.dart';
import 'package:test/test.dart';

void main() {
  test('runs files without @TestOn', () {
    expect(runsOnThisVm("import 'package:test/test.dart';"), isTrue);
  });

  test('leaves out browser only files', () {
    expect(runsOnThisVm("@TestOn('browser')\nlibrary;\n"), isFalse);
    expect(runsOnThisVm('@TestOn("js")\n'), isFalse);
    expect(runsOnThisVm("@TestOn('chrome || firefox')\n"), isFalse);
  });

  test('runs files for the vm or this host', () {
    expect(runsOnThisVm("@TestOn('vm')\n"), isTrue);
    expect(runsOnThisVm("@TestOn('!browser')\n"), isTrue);
    expect(runsOnThisVm("@TestOn('mac-os || linux || windows')\n"), isTrue);
  });

  test('leaves the decision to the worker for an invalid selector', () {
    expect(runsOnThisVm("@TestOn('(((')\n"), isTrue);
  });
}

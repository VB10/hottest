import 'dart:io';

import 'package:hottest/src/compile/kernel_cache.dart';
import 'package:test/test.dart';

Directory tempDir() {
  final dir = Directory.systemTemp.createTempSync('hottest_kernel_cache_test');
  addTearDown(() => dir.deleteSync(recursive: true));
  return dir;
}

void main() {
  test('a copy has the same content, and writing to it leaves the original', () {
    final dir = tempDir();
    final original = File('${dir.path}/original.dill')..writeAsStringSync('kernel');

    cloneOrCopy(original, '${dir.path}/copy.dill');
    final copy = File('${dir.path}/copy.dill');
    expect(copy.readAsStringSync(), 'kernel');

    copy.writeAsStringSync('changed', mode: FileMode.append);
    expect(copy.readAsStringSync(), 'kernelchanged');
    expect(original.readAsStringSync(), 'kernel');
  });

  test('a destination that exists is overwritten, which clonefile refuses', () {
    final dir = tempDir();
    final original = File('${dir.path}/original.dill')..writeAsStringSync('kernel');
    final copy = File('${dir.path}/copy.dill')..writeAsStringSync('stale');

    cloneOrCopy(original, copy.path);

    expect(copy.readAsStringSync(), 'kernel');
  });
}

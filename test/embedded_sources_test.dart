import 'dart:io';

import 'package:test/test.dart';

import '../tool/embed_sources.dart';

void main() {
  test('lib/src/embedded_sources.dart is up to date, dart run tool/embed_sources.dart writes it', () {
    expect(File('lib/src/embedded_sources.dart').readAsStringSync(), embeddedSources(Directory.current.path));
  });
}

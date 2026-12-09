import 'dart:io';

import 'package:hottest/src/cli/options.dart';
import 'package:hottest/src/project/sdk.dart';
import 'package:test/test.dart';

void main() {
  late Directory directory;
  late String config;
  final resolved = DateTime(2026, 1, 1, 12);

  setUp(() {
    directory = Directory.systemTemp.createTempSync('hottest_package_config_');
    config = '${directory.path}/package_config.json';
    File(config)
      ..writeAsStringSync('{}')
      ..setLastModifiedSync(resolved);
  });

  tearDown(() => directory.deleteSync(recursive: true));

  String write(String name, DateTime modified) {
    final path = '${directory.path}/$name';
    File(path)
      ..writeAsStringSync('')
      ..setLastModifiedSync(modified);
    return path;
  }

  test('accepts a package config written after its inputs', () {
    final pubspec = write('pubspec.yaml', resolved.subtract(const Duration(minutes: 1)));
    final lockfile = write('pubspec.lock', resolved);

    checkPackageConfigCurrent(config, [pubspec, lockfile]);
  });

  test('refuses a package config older than the pubspec', () {
    final pubspec = write('pubspec.yaml', resolved.add(const Duration(seconds: 1)));

    expect(
      () => checkPackageConfigCurrent(config, [pubspec]),
      throwsA(isA<UsageException>().having((it) => it.message, 'message', contains('pubspec.yaml changed after'))),
    );
  });

  test('refuses a package config older than the lockfile', () {
    final lockfile = write('pubspec.lock', resolved.add(const Duration(seconds: 1)));

    expect(() => checkPackageConfigCurrent(config, [lockfile]), throwsA(isA<UsageException>()));
  });

  test('ignores inputs that do not exist', () {
    checkPackageConfigCurrent(config, ['${directory.path}/pubspec_overrides.yaml']);
  });
}

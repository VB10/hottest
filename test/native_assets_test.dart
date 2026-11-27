import 'dart:io';

import 'package:hottest/src/native_assets.dart';
import 'package:test/test.dart';

void main() {
  test('a package without build hooks writes no native assets', () async {
    final file = File('${Directory.systemTemp.createTempSync('hottest_native_assets').path}/native_assets.json');
    final hasHooks = await buildNativeAssets(
      dartExecutable: Platform.resolvedExecutable,
      packageConfigPath: '.dart_tool/package_config.json',
      runPackage: 'hottest',
      nativeAssetsFile: file,
    );
    expect(hasHooks, isFalse);
    expect(file.existsSync(), isFalse);
  });

  test('a project resolved by a pub without a package graph writes no native assets', () async {
    final dir = Directory.systemTemp.createTempSync('hottest_native_assets');
    final config = File('.dart_tool/package_config.json').copySync('${dir.path}/package_config.json');
    final file = File('${dir.path}/native_assets.json');
    final hasHooks = await buildNativeAssets(
      dartExecutable: Platform.resolvedExecutable,
      packageConfigPath: config.path,
      runPackage: 'hottest',
      nativeAssetsFile: file,
    );
    expect(hasHooks, isFalse);
    expect(file.existsSync(), isFalse);
  });
}

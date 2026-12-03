import 'dart:io';

import 'package:hottest/src/snapshot.dart';

/// Starts hottest from a snapshot, compiled once per change of hottest.
///
/// This file imports only dart:io, so it compiles in a blink, while
/// `bin/hottest.dart` with the analyzer takes seconds from source.
Future<void> main(List<String> args) async {
  final hottestRoot = File.fromUri(Platform.script).parent.parent.path;
  final version = Platform.version.split(' ').first;
  final home = Platform.environment['HOME'] ?? Directory.systemTemp.path;
  // Like cacheRoot, which this file does not import to compile fast.
  final xdg = Platform.environment['XDG_CACHE_HOME'] ?? '';
  final cache = xdg.isEmpty ? '$home/.cache' : xdg;
  exit(
    await runHottestSnapshot(
      dart: Platform.resolvedExecutable,
      hottestRoot: hottestRoot,
      packages: '$hottestRoot/.dart_tool/package_config.json',
      snapshot: File('$cache/hottest/dart-$version/hottest.dill'),
      args: args,
    ),
  );
}

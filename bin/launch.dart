import 'dart:io';

import 'package:shuttle/src/snapshot.dart';

/// Starts shuttle from a snapshot, compiled once per change of shuttle.
///
/// This file imports only dart:io, so it compiles in a blink, while
/// `bin/shuttle.dart` with the analyzer takes seconds from source.
Future<void> main(List<String> args) async {
  final shuttleRoot = File.fromUri(Platform.script).parent.parent.path;
  final version = Platform.version.split(' ').first;
  final home = Platform.environment['HOME'] ?? Directory.systemTemp.path;
  exit(
    await runShuttleSnapshot(
      dart: Platform.resolvedExecutable,
      shuttleRoot: shuttleRoot,
      packages: '$shuttleRoot/.dart_tool/package_config.json',
      snapshot: File('$home/.cache/shuttle/dart-$version/shuttle.dill'),
      args: args,
    ),
  );
}

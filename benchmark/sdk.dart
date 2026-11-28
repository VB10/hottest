// The Flutter SDK of a fixture.
import 'dart:io';

/// The Flutter SDK [fixture] runs on, for both runners.
///
/// A fixture with `"flutter": "<version>"` runs on the version its project
/// pins, a tag or a commit of flutter/flutter, which puro2 installs once into
/// `~/.puro/envs`. Without one it runs on [defaultRoot].
Future<String> flutterRootOf(Map<String, dynamic> fixture, String defaultRoot) async {
  final version = fixture['flutter'] as String?;
  if (version == null || fixture['sdk'] == true) {
    return defaultRoot;
  }
  // puro2 takes a version as the name of an environment, anything else must
  // be a lowercase identifier.
  final name = RegExp(r'^\d+\.\d+\.\d+$').hasMatch(version)
      ? version
      : 'bench_${version.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '_')}';
  final home = Platform.environment['PURO_ROOT'] ?? '${Platform.environment['HOME']}/.puro';
  final root = '$home/envs/$name/flutter';
  if (!File('$root/bin/flutter').existsSync()) {
    final puro = Platform.environment['PURO2'] ?? (File('$home/bin/puro2').existsSync() ? '$home/bin/puro2' : 'puro2');
    await _run([puro, '--no-update-check', 'create', name, version]);
    // sky_engine too, which pub get of a Dart package needs.
    await _run(['$root/bin/flutter', 'precache']);
  }
  return root;
}

Future<void> _run(List<String> command) async {
  stdout.writeln('\$ ${command.join(' ')}');
  final process = await Process.start(command.first, command.sublist(1), mode: ProcessStartMode.inheritStdio);
  final exitCode = await process.exitCode;
  if (exitCode != 0) {
    throw ProcessException(command.first, command.sublist(1), 'failed with exit code $exitCode', exitCode);
  }
}

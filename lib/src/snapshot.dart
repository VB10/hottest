import 'dart:io';

/// Runs `bin/shuttle.dart` of [shuttleRoot] with [dart] from [snapshot], and
/// returns its exit code.
///
/// Compiling shuttle from source takes seconds on every start, a kernel
/// snapshot starts in a few hundred milliseconds, a [native] executable in a
/// few. It is compiled again when a source of shuttle or [packages] changed.
Future<int> runShuttleSnapshot({
  required String dart,
  required String shuttleRoot,
  required String packages,
  required File snapshot,
  required List<String> args,
  Map<String, String> environment = const {},
  bool native = false,
}) async {
  final stamp = File('${snapshot.path}.stamp');
  final fingerprint = _fingerprintOf(shuttleRoot, packages);
  if (!snapshot.existsSync() || !stamp.existsSync() || stamp.readAsStringSync() != fingerprint) {
    stderr.writeln('Compiling shuttle');
    snapshot.parent.createSync(recursive: true);
    // Another shuttle starting at the same time must not run a half written file.
    final partial = '${snapshot.path}.$pid';
    final compile = await Process.run(dart, [
      'compile',
      if (native) 'exe' else 'kernel',
      '--packages=$packages',
      '$shuttleRoot/bin/shuttle.dart',
      '-o',
      partial,
    ]);
    if (compile.exitCode != 0) {
      stderr
        ..write(compile.stdout)
        ..write(compile.stderr);
      return compile.exitCode;
    }
    File(partial).renameSync(snapshot.path);
    stamp.writeAsStringSync(fingerprint);
  }
  final process = await Process.start(
    native ? snapshot.path : dart,
    [
      if (!native) ...['--packages=$packages', snapshot.path],
      ...args,
    ],
    mode: ProcessStartMode.inheritStdio,
    environment: {
      'SHUTTLE_ROOT': shuttleRoot,
      // A native executable is no Dart VM that knows its SDK.
      'SHUTTLE_DART_SDK': File(dart).parent.parent.path,
      ...environment,
    },
  );
  return process.exitCode;
}

String _fingerprintOf(String shuttleRoot, String packages) {
  final files = [
    for (final folder in const ['bin', 'lib'])
      ...Directory('$shuttleRoot/$folder').listSync(recursive: true).whereType<File>(),
    File('$shuttleRoot/pubspec.lock'),
    File(packages),
  ]..sort((a, b) => a.path.compareTo(b.path));
  return [for (final file in files) '${file.path} ${file.lastModifiedSync().microsecondsSinceEpoch}'].join('\n');
}

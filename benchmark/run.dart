// Benchmarks `flutter test` / `dart test` against hottest on the fixtures in
// fixtures.json. See benchmark/README.md for the rules this script follows.
//
//   dart benchmark/run.dart --flutter-root=<sdk> [--fixtures=a,b] \
//     [--scenarios=warm,edit,cold,watch] [--runs=5] [--concurrency=8] \
//     [--fixtures-file=top_packages.json]
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'gold_cache.dart';

final _benchmarkDir = File.fromUri(Platform.script).parent;
final _hottest = '${_benchmarkDir.parent.path}/bin/hottest';
const _timeout = Duration(minutes: 30);

// `flutter test -r expanded` ends with `00:05 +445 ~2 -1: Some tests failed.`
final _officialSummary = RegExp(
  r'^\d+:\d+ \+(\d+)(?: ~(\d+))?(?: -(\d+))?: (?:All tests passed|Some tests failed)',
  multiLine: true,
);
// hottest ends with `✗ 1 failed  ✓ 444 passed  ○ 2 skipped  ⚠ 3 flaky  in 2.1s on 8 workers`
final _hottestSummary = RegExp(r'(?:✗ (\d+) failed\s+)?✓ (\d+) passed(?:\s+○ (\d+) skipped)?(?:\s+⚠ (\d+) flaky)?');

late final Map<String, String> _env;
late final String _flutterRoot;
late final int _concurrency;
late final Directory _logDir;
var _logIndex = 0;

/// The stand-in for Skia Gold of the fixture that runs, see gold_cache.dart.
GoldCache? _gold;

Future<void> main(List<String> arguments) async {
  final args = {
    for (final argument in arguments)
      if (argument.startsWith('--') && argument.contains('='))
        argument.substring(2, argument.indexOf('=')): argument.substring(argument.indexOf('=') + 1),
  };
  _flutterRoot = Directory(args['flutter-root'] ?? _fail('--flutter-root=<flutter sdk> is required')).absolute.path;
  _concurrency = int.parse(args['concurrency'] ?? '8');
  final runs = int.parse(args['runs'] ?? '5');
  final fixturesDir = Directory(args['fixtures-dir'] ?? '${_benchmarkDir.path}/.fixtures').absolute.path;
  final fixturesFile = fixturesFileOf(args['fixtures-file']);
  final all = jsonDecode(fixturesFile.readAsStringSync()) as Map<String, dynamic>;
  final names = args['fixtures']?.split(',') ?? all.keys.toList();
  final scenarios = args['scenarios']?.split(',') ?? ['warm', 'edit', 'cold', 'watch'];

  final stamp = DateTime.now().toUtc().toIso8601String().replaceAll(':', '').split('.').first;
  final outDir = Directory('${_benchmarkDir.path}/results/$stamp')..createSync(recursive: true);
  _logDir = Directory('${outDir.path}/logs')..createSync();
  // hottest's own cache starts empty and lives only in this run.
  final cacheHome = Directory('${outDir.path}/xdg_cache')..createSync();
  const ignoredEnvironment = {'CI', 'HOTTEST_PROFILE', 'HOTTEST_RELAUNCHED', 'FLUTTER_ROOT'};
  _env = {
    ...Platform.environment,
    'PATH': '$_flutterRoot/bin:${Platform.environment['PATH']}',
    'XDG_CACHE_HOME': cacheHome.path,
    'FLUTTER_SUPPRESS_ANALYTICS': 'true',
    'NO_COLOR': '1',
  }..removeWhere((key, _) => ignoredEnvironment.contains(key));

  final results = <String, dynamic>{
    'started_utc': DateTime.now().toUtc().toIso8601String(),
    'machine': await _machine(),
    'flutter': await _capture(['$_flutterRoot/bin/flutter', '--version', '--machine']),
    'hottest_commit': await _capture(['git', '-C', _benchmarkDir.parent.path, 'rev-parse', 'HEAD']),
    'hottest_dirty': (await _capture(['git', '-C', _benchmarkDir.parent.path, 'status', '--porcelain'])).isNotEmpty,
    'fixtures_file': fixturesFile.uri.pathSegments.last,
    'concurrency': _concurrency,
    'runs': runs,
    'fixtures': <String, dynamic>{},
  };
  void save() =>
      File('${outDir.path}/results.json').writeAsStringSync(const JsonEncoder.withIndent(' ').convert(results));

  for (final name in names) {
    final fixture = all[name] as Map<String, dynamic>? ?? _fail('unknown fixture $name');
    final base = fixture['sdk'] == true ? _flutterRoot : '$fixturesDir/${fixture['checkout'] ?? name}';
    final root = '$base/${fixture['path']}';
    // A pub workspace member, like the framework, finds its config in the workspace root.
    if (!File('$root/.dart_tool/package_config.json').existsSync() &&
        !File('$root/.dart_tool/pub/workspace_ref.json').existsSync()) {
      _fail('$root is not prepared, run benchmark/prepare.dart first');
    }
    final isDart = fixture['dart'] == true;
    final official = [
      if (isDart) '$_flutterRoot/bin/dart' else '$_flutterRoot/bin/flutter',
      'test',
      '--concurrency=$_concurrency',
      '--reporter=expanded',
    ];
    // `flutter test` lets tests reach the network, like Flutter's golden
    // comparator, so hottest gets it too.
    final hottest = [
      _hottest,
      '--workers=$_concurrency',
      '--allow-network',
      if (isDart) '--dart-binary=$_flutterRoot/bin/dart',
    ];
    // A fixture without a file to edit has no edit and watch scenarios.
    final editPath = fixture['edit'] as String?;
    final edit = editPath == null ? null : File('$root/$editPath');
    final original = edit?.readAsBytesSync();
    final out = <String, dynamic>{
      'root': root,
      'commit': await _capture(['git', '-C', root, 'rev-parse', 'HEAD']),
    };
    (results['fixtures'] as Map<String, dynamic>)[name] = out;
    var editCount = 0;
    void editSource() =>
        edit!.writeAsBytesSync([...original!, ...utf8.encode('\nint benchmarkEdit${++editCount}() => $editCount;\n')]);
    void restoreSource() {
      if (edit != null) {
        edit.writeAsBytesSync(original!);
      }
    }

    GoldPatch? goldPatch;
    StreamSubscription<ProcessSignal>? interrupted;
    if (fixture['gold_cache'] == true) {
      // Kept between benchmarks, the reference runs fill what is missing.
      _gold = await GoldCache.start(Directory('$fixturesDir/gold_cache'));
      _env[GoldPatch.portVariable] = '${_gold!.port}';
      goldPatch = GoldPatch.apply(_flutterRoot);
      interrupted = ProcessSignal.sigint.watch().listen((_) {
        goldPatch?.restore();
        restoreSource();
        exit(130);
      });
    }

    try {
      // Both get one discarded run first: SDK snapshots, OS file cache, the
      // answers of Skia Gold, and the counts every later run must match.
      final reference = await _run(name, 'reference', official, root);
      await _run(name, 'reference', hottest, root);
      out['expected'] = reference.counts;
      stdout.writeln('$name: ${reference.counts}');

      for (final scenario in scenarios) {
        Future<void> Function()? prepare;
        switch (scenario) {
          case 'warm':
            break;
          case 'edit':
            if (edit == null) {
              continue;
            }
            prepare = () async => editSource();
          case 'cold':
            prepare = () async {
              // hottest's compile caches, but not native/, the executable
              // bin/hottest compiles of itself: an installed hottest has none.
              for (final path in [
                '$root/build',
                '$root/.dart_tool/flutter_build',
                '${cacheHome.path}/hottest/kernel',
                '${cacheHome.path}/hottest/packages',
              ]) {
                final dir = Directory(path);
                if (dir.existsSync()) {
                  dir.deleteSync(recursive: true);
                }
              }
            };
          case 'watch':
            final watch = fixture['watch'] as String?;
            if (watch == null || edit == null) {
              continue;
            }
            out['watch'] = await _watch(name, root, official, hottest, watch, editSource, runs);
            save();
            continue;
          default:
            _fail('unknown scenario $scenario');
        }
        out[scenario] = await _compare(name, scenario, root, official, hottest, runs, prepare, reference.counts);
        save();
      }
    } finally {
      restoreSource();
      goldPatch?.restore();
      await interrupted?.cancel();
      final gold = _gold;
      if (gold != null) {
        out['gold_cache'] = {'hits': gold.hits, 'misses': gold.misses};
        await gold.close();
        _gold = null;
      }
    }
    save();
  }
  results['finished_utc'] = DateTime.now().toUtc().toIso8601String();
  save();
  stdout.writeln('\nResults: ${outDir.path}/results.json');
  _printTable(results);
}

/// Runs both commands [runs] times, alternating which one goes first in each
/// round, so drift in machine state hits both alike.
Future<Map<String, dynamic>> _compare(
  String name,
  String scenario,
  String root,
  List<String> official,
  List<String> hottest,
  int runs,
  Future<void> Function()? prepare,
  Map<String, int>? expected,
) async {
  final rows = {'official': <_Run>[], 'hottest': <_Run>[]};
  for (var round = 0; round < runs; round++) {
    final order = round.isEven ? ['official', 'hottest'] : ['hottest', 'official'];
    for (final runner in order) {
      await prepare?.call();
      final run = await _run(name, scenario, runner == 'official' ? official : hottest, root);
      // A suite that fails on this machine is still a fair comparison when
      // both runners fail the same tests.
      run.valid = (run.exitCode == 0) == (expected?['failed'] == 0) && _sameCounts(run.counts, expected);
      // A run that waited on Skia Gold measured its rate limit, see gold_cache.dart.
      if ((run.goldMisses ?? 0) > 0) {
        run.valid = false;
      }
      rows[runner]!.add(run);
    }
  }
  return {
    for (final MapEntry(:key, :value) in rows.entries)
      key: {
        'command': (key == 'official' ? official : hottest).join(' '),
        ..._stats(value.map((run) => run.seconds).toList()),
        'all_valid': value.every((run) => run.valid),
        'trials': [for (final run in value) run.toJson()],
      },
  };
}

/// Time from saving a source file to the test result: `flutter test <file>`
/// after the save, against a running `hottest --watch <file>`.
Future<Map<String, dynamic>> _watch(
  String name,
  String root,
  List<String> official,
  List<String> hottest,
  String file,
  void Function() editSource,
  int runs,
) async {
  final officialRuns = <_Run>[];
  for (var i = 0; i < runs; i++) {
    editSource();
    officialRuns.add(await _run(name, 'watch', [...official, file], root));
  }

  final seconds = <double>[];
  final log = File('${_logDir.path}/${(++_logIndex).toString().padLeft(3, '0')}-$name-watch-hottest.log').openWrite();
  await _waitIdle();
  final process = await Process.start(
    hottest.first,
    [...hottest.skip(1), '--watch', file],
    workingDirectory: root,
    environment: _env,
    includeParentEnvironment: false,
  );
  final summaries = StreamController<int>();
  for (final stream in [process.stdout, process.stderr]) {
    stream.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
      log.writeln(line);
      final match = _hottestSummary.firstMatch(line);
      if (match != null) {
        summaries.add(int.parse(match.group(2)!));
      }
    });
  }
  final queue = StreamIterator(summaries.stream);
  int? passed;
  try {
    if (!await queue.moveNext().timeout(_timeout)) {
      throw StateError('hottest --watch ended before its first run');
    }
    passed = queue.current;
    for (var i = 0; i < runs; i++) {
      // Let the file watcher settle between saves.
      await Future<void>.delayed(const Duration(seconds: 2));
      final stopwatch = Stopwatch()..start();
      editSource();
      if (!await queue.moveNext().timeout(_timeout)) {
        throw StateError('hottest --watch ended');
      }
      seconds.add(stopwatch.elapsedMicroseconds / 1e6);
      if (queue.current != passed) {
        throw StateError('watch rerun passed ${queue.current}, first run $passed');
      }
      stdout.writeln('$name watch hottest ${seconds.last.toStringAsFixed(3)}s');
    }
  } finally {
    process.kill();
    await process.exitCode;
    await log.close();
  }
  return {
    'file': file,
    'official': {
      ..._stats(officialRuns.map((run) => run.seconds).toList()),
      'trials': [for (final run in officialRuns) run.toJson()],
    },
    'hottest': {..._stats(seconds), 'passed': passed},
  };
}

Future<_Run> _run(String name, String scenario, List<String> command, String root) async {
  await _waitIdle();
  final runner = command.first == _hottest ? 'hottest' : 'official';
  final logFile = File('${_logDir.path}/${(++_logIndex).toString().padLeft(3, '0')}-$name-$scenario-$runner.log');
  final goldMisses = _gold?.misses;
  final stopwatch = Stopwatch()..start();
  final process = await Process.start(
    command.first,
    command.sublist(1),
    workingDirectory: root,
    environment: _env,
    includeParentEnvironment: false,
  );
  // A hung run is killed, so it fails instead of blocking the benchmark.
  final killer = Timer(_timeout, process.kill);
  final output = StringBuffer();
  Future<void> collect(Stream<List<int>> stream) async {
    await for (final text in stream.transform(utf8.decoder)) {
      output.write(text);
    }
  }

  await Future.wait([collect(process.stdout), collect(process.stderr), process.stdin.close()]);
  final exitCode = await process.exitCode;
  stopwatch.stop();
  killer.cancel();
  logFile.writeAsStringSync('\$ ${command.join(' ')}\n$output');
  final run = _Run(
    command,
    stopwatch.elapsedMicroseconds / 1e6,
    exitCode,
    _counts(runner, output.toString()),
    logFile.path,
  )..goldMisses = goldMisses == null ? null : _gold!.misses - goldMisses;
  stdout.writeln('$name $scenario $runner ${run.seconds.toStringAsFixed(3)}s exit=$exitCode ${run.counts}');
  return run;
}

Map<String, int>? _counts(String runner, String output) {
  if (runner == 'official') {
    final match = _officialSummary.allMatches(output).lastOrNull;
    if (match == null) {
      return null;
    }
    return {
      'passed': int.parse(match.group(1)!),
      'skipped': int.parse(match.group(2) ?? '0'),
      'failed': int.parse(match.group(3) ?? '0'),
    };
  }
  final match = _hottestSummary.allMatches(output).lastOrNull;
  if (match == null) {
    return null;
  }
  return {
    // A flaky test passed in a fresh worker, so it passed.
    'passed': int.parse(match.group(2)!) + int.parse(match.group(4) ?? '0'),
    'skipped': int.parse(match.group(3) ?? '0'),
    'failed': int.parse(match.group(1) ?? '0'),
  };
}

bool _sameCounts(Map<String, int>? a, Map<String, int>? b) {
  if (a == null || b == null) {
    return false;
  }
  return a['passed'] == b['passed'] && a['skipped'] == b['skipped'] && a['failed'] == b['failed'];
}

/// Waits until no test process of either runner is left, like the package
/// kernels hottest compiles after it exited, so no run pays for another.
Future<void> _waitIdle() async {
  final deadline = DateTime.now().add(const Duration(minutes: 10));
  while (DateTime.now().isBefore(deadline)) {
    final result = await Process.run('pgrep', [
      '-f',
      'flutter_tester|frontend_server|hottest-[0-9]|flutter_tools.snapshot',
    ]);
    if ((result.stdout as String).trim().isEmpty) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
  _fail('test processes are still running after 10 minutes');
}

Map<String, dynamic> _stats(List<double> values) {
  final sorted = [...values]..sort();
  final middle = sorted.length ~/ 2;
  double? median;
  if (sorted.isNotEmpty) {
    median = sorted.length.isOdd ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2;
  }
  return {'median_s': median, 'min_s': sorted.firstOrNull, 'max_s': sorted.lastOrNull, 'samples_s': values};
}

void _printTable(Map<String, dynamic> results) {
  stdout.writeln('\n| fixture | scenario | official median | hottest median | speedup | valid |');
  stdout.writeln('|---|---|---:|---:|---:|---|');
  for (final MapEntry(key: name, value: fixture as Map<String, dynamic>)
      in (results['fixtures'] as Map<String, dynamic>).entries) {
    for (final scenario in ['warm', 'edit', 'cold', 'watch']) {
      final row = fixture[scenario] as Map<String, dynamic>?;
      if (row == null) {
        continue;
      }
      final official = (row['official'] as Map<String, dynamic>)['median_s'] as double;
      final hottest = (row['hottest'] as Map<String, dynamic>)['median_s'] as double;
      // A speedup of runs with other results than flutter test means nothing.
      final valid = [row['official'], row['hottest']].every((it) => (it as Map<String, dynamic>)['all_valid'] == true);
      stdout.writeln(
        '| $name | $scenario | ${official.toStringAsFixed(2)} s | ${hottest.toStringAsFixed(2)} s | ${(official / hottest).toStringAsFixed(1)}× | ${valid ? 'yes' : 'no, see results.json'} |',
      );
    }
  }
}

/// fixtures.json, or another fixtures file, as a path or a name in benchmark/.
File fixturesFileOf(String? argument) {
  if (argument == null) {
    return File('${_benchmarkDir.path}/fixtures.json');
  }
  final file = File(argument);
  return file.existsSync() ? file.absolute : File('${_benchmarkDir.path}/$argument');
}

Future<Map<String, dynamic>> _machine() async {
  return {
    'os': Platform.operatingSystemVersion,
    'cpu': await _capture(['sysctl', '-n', 'machdep.cpu.brand_string']),
    'logical_cpus': Platform.numberOfProcessors,
    'memory_bytes': await _capture(['sysctl', '-n', 'hw.memsize']),
    'load_average': await _capture(['sysctl', '-n', 'vm.loadavg']),
  };
}

Future<String> _capture(List<String> command) async {
  try {
    final result = await Process.run(command.first, command.sublist(1));
    return (result.stdout as String).trim();
  } on ProcessException {
    return '';
  }
}

Never _fail(String message) {
  stderr.writeln(message);
  exit(64);
}

class _Run {
  _Run(this.command, this.seconds, this.exitCode, this.counts, this.log);

  final List<String> command;
  final double seconds;
  final int exitCode;
  final Map<String, int>? counts;
  final String log;
  bool valid = true;

  /// Requests the Skia Gold stand-in did not know and sent to Gold, which
  /// waited on its rate limit.
  int? goldMisses;

  Map<String, dynamic> toJson() => {
    'seconds': seconds,
    'exit_code': exitCode,
    'counts': counts,
    'valid': valid,
    'gold_cache_misses': ?goldMisses,
    'log': log,
  };
}

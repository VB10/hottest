// Experimental runner for robot tests.
//
// Replaces `flutter test` for robot tests:
// - Compiles one entrypoint holding every robot test, and only when a source
//   changed. Recompiles are incremental, initialized from the previous dill.
// - Starts N warm flutter_tester workers and hands out single tests,
//   longest first (from the previous run's timings), so the work balances
//   per test instead of per file.
// - Shows a test's output only when it fails.
// - Kills a worker whose test exceeds the hard timeout and starts a new one.
// - --check-static-state warns about static fields the tests changed,
//   which can make a test pass alone but fail after others. Prefixes of
//   fields that every test resets on purpose go in
//   tool/static_state_ignore.txt, one per line.
// - --watch keeps compiler and workers alive. A file change is compiled
//   incrementally and hot reloaded into the warm workers, which then rerun
//   the selected tests.
//
// Usage: dart tool/robot_runner.dart [--workers=N] [--no-asserts]
//          [--dart-flags=...] [--name=substring] [--force-compile] [--watch]
//          [--all] [--exclude=test/a_test.dart,test/b_test.dart]
//          [--fresh-worker-per-test] [--check-static-state] [--verbose]
import 'dart:async';
import 'dart:convert';
import 'dart:io';

// ignore: depend_on_referenced_packages
import 'package:vm_service/vm_service.dart' as vm;
// ignore: depend_on_referenced_packages
import 'package:vm_service/vm_service_io.dart' as vm_io;

import 'src/static_state.dart';

const _protocolPrefix = '\u0001ROBOT ';
const _outDir = 'build/robot_runner';
const _hardTimeout = Duration(seconds: 90);

Future<void> main(List<String> args) async {
  final options = _Options.parse(args);
  if (options.watch) {
    await _watch(options);
    return;
  }
  exit(await _runOnce(options));
}

Future<int> _runOnce(_Options options) async {
  final total = Stopwatch()..start();
  final sdk = _FlutterSdk.locate();
  final phases = <String, int>{};

  var phase = Stopwatch()..start();
  final entry = _writeEntry(options);
  final dill = File('$_outDir/entry${options.dillSuffix}.dill');
  final fingerprintFile = File('${dill.path}.fingerprint');
  final fingerprint = _fingerprint();
  final upToDate =
      !options.forceCompile &&
      dill.existsSync() &&
      fingerprintFile.existsSync() &&
      fingerprintFile.readAsStringSync() == fingerprint;
  phases['scan'] = phase.elapsedMilliseconds;

  phase = Stopwatch()..start();
  if (!upToDate) {
    final compiler = await _FrontendServer.start(sdk, dill, options);
    await compiler.compile(entry);
    await compiler.quit();
    fingerprintFile.writeAsStringSync(fingerprint);
  }
  phases[upToDate ? 'compile (cached)' : 'compile'] = phase.elapsedMilliseconds;

  phase = Stopwatch()..start();
  final pool = _WorkerPool(sdk, dill, options);
  final names = await pool.start();
  phases['workers ready'] = phase.elapsedMilliseconds;

  phase = Stopwatch()..start();
  final results = await pool.runAll(names, options.name);
  phases['tests'] = phase.elapsedMilliseconds;
  if (options.checkStaticState) {
    phase = Stopwatch()..start();
    _reportStaticState(await pool.staticStateChanges(), verbose: options.verbose);
    phases['static state check'] = phase.elapsedMilliseconds;
  }
  await pool.exit();

  _report(names, results);
  final failed = results.values.where((r) => !r.passed).length;
  final testMs = results.values.fold<int>(0, (sum, r) => sum + r.ms);
  stdout.writeln(
    '${results.length - failed} passed, $failed failed, '
    '${options.workers} workers, sum of test time ${testMs}ms',
  );
  for (final e in phases.entries) {
    stdout.writeln('  ${e.key.padRight(18)} ${e.value}ms');
  }
  stdout.writeln('  ${'total'.padRight(18)} ${total.elapsedMilliseconds}ms');
  return failed == 0 ? 0 : 1;
}

/// Keeps compiler and workers alive and hot reloads source changes.
Future<void> _watch(_Options options) async {
  final sdk = _FlutterSdk.locate();
  final entry = _writeEntry(options);
  final dill = File('$_outDir/watch.dill');

  var phase = Stopwatch()..start();
  final compiler = await _FrontendServer.start(sdk, dill, options);
  await compiler.compile(entry);
  stdout.writeln('compiled in ${phase.elapsedMilliseconds}ms');

  phase = Stopwatch()..start();
  final pool = _WorkerPool(sdk, dill, options);
  var names = await pool.start();
  stdout.writeln('${options.workers} workers ready in ${phase.elapsedMilliseconds}ms');

  var filter = options.name;
  Future<void> runSelected() async {
    final stopwatch = Stopwatch()..start();
    final results = await pool.runAll(names, filter);
    final failed = _report(names, results);
    stdout.writeln(
      '${results.length - failed} passed, $failed failed '
      'in ${stopwatch.elapsedMilliseconds}ms (filter: ${filter ?? 'all'})',
    );
  }

  await runSelected();
  stdout.writeln('Watching lib/ and test/. Enter reruns, typing text sets the name filter, q quits.');

  var busy = Future<void>.value();
  void serialize(Future<void> Function() action) {
    busy = busy.then((_) => action()).catchError((Object e, StackTrace s) {
      stderr.writeln('$e\n$s');
    });
  }

  final changed = <Uri>{};
  Timer? debounce;
  void onChange(FileSystemEvent event) {
    if (!event.path.endsWith('.dart')) {
      return;
    }
    changed.add(_importUri(event.path));
    debounce?.cancel();
    debounce = Timer(const Duration(milliseconds: 50), () {
      final files = changed.toList();
      changed.clear();
      serialize(() async {
        final stopwatch = Stopwatch()..start();
        final delta = await compiler.recompile(entry, files);
        if (delta == null) {
          stdout.writeln('compile failed, fix the error and save again');
          return;
        }
        final compileMs = stopwatch.elapsedMilliseconds;
        final reloaded = await pool.hotReload(delta);
        if (!reloaded) {
          compiler.reject();
          stdout.writeln('hot reload rejected the change, restart the watcher');
          return;
        }
        compiler.accept();
        names = await pool.redeclare();
        stdout.writeln(
          '${files.map((f) => f.pathSegments.last).join(', ')}: '
          'compiled in ${compileMs}ms, reloaded in ${stopwatch.elapsedMilliseconds - compileMs}ms',
        );
        await runSelected();
      });
    });
  }

  for (final dir in ['lib', 'test']) {
    Directory(dir).watch(recursive: true).listen(onChange);
  }

  await for (final line in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    if (line == 'q') {
      break;
    }
    if (line.isNotEmpty) {
      filter = line;
    }
    serialize(runSelected);
  }
  await busy;
  await pool.exit();
  await compiler.quit();
  exit(0);
}

/// The URI the entrypoint imports [path] with, which the compiler needs to
/// invalidate it.
Uri _importUri(String path) {
  final root = '${Directory.current.path}/';
  final relative = path.startsWith(root) ? path.substring(root.length) : path;
  if (relative.startsWith('lib/')) {
    return Uri.parse('package:${_packageName()}/${relative.substring('lib/'.length)}');
  }
  return File(relative).absolute.uri;
}

String _packageName() {
  final name = RegExp(r'^name:\s*(\S+)', multiLine: true).firstMatch(File('pubspec.yaml').readAsStringSync());
  return name!.group(1)!;
}

void _reportStaticState(List<StaticChange> changes, {required bool verbose}) {
  final ignoreFile = File('tool/static_state_ignore.txt');
  final lines = ignoreFile.existsSync() ? ignoreFile.readAsLinesSync() : const <String>[];
  final ignored = lines.map((it) => it.trim()).where((it) => it.isNotEmpty && !it.startsWith('#')).toList();
  // Test files show relative to the project, so the ignore file is portable.
  final root = Directory.current.uri.toString();
  String nameOf(StaticChange change) => change.field.qualifiedName.replaceFirst(root, '');
  final risks = changes.where((it) => it.isRisk && !ignored.any(nameOf(it).startsWith)).toList();
  final ownPrefix = 'package:${_packageName()}/';
  bool isOwn(StaticChange change) {
    final uri = change.field.libraryUri;
    return uri.startsWith(ownPrefix) || uri.startsWith('file:');
  }

  final own = risks.where(isOwn).toList();
  final changed = own.where((it) => it.kind != StaticChangeKind.initialized).toList();
  final shared = own.where((it) => it.kind == StaticChangeKind.initialized).toList();
  final dependencies = risks.where((it) => !isOwn(it)).toList();
  if (risks.isEmpty) {
    stdout.writeln('Static state: the tests changed no static field they could share.');
    return;
  }
  void printAll(List<StaticChange> changes) {
    for (final change in changes) {
      final finalNote = change.field.isFinal ? ', final' : '';
      stdout.writeln('  ${change.kind.name}$finalNote  ${nameOf(change)}: ${change.before} -> ${change.after}');
    }
  }

  if (changed.isNotEmpty) {
    stdout.writeln(
      '\n⚠ The tests changed ${changed.length} static field(s) of this project. '
      'A test that relies on one can pass alone but fail after others:',
    );
    printAll(changed);
  }
  if (shared.isNotEmpty) {
    stdout.writeln(
      '\n${shared.length} static collection(s) of this project were created during the tests and are shared by '
      'every later test. They leak once a test changes them.',
    );
    if (verbose) {
      printAll(shared);
    }
  }
  if (dependencies.isNotEmpty) {
    stdout.writeln('\n${dependencies.length} static field(s) of dependencies changed.');
    if (verbose) {
      printAll(dependencies);
    }
  }
  if (!verbose && (shared.isNotEmpty || dependencies.isNotEmpty)) {
    stdout.writeln('--verbose lists them.');
  }
  stdout.writeln('Fields every test resets on purpose belong in ${ignoreFile.path}, one prefix per line.');
}

/// Prints failures and returns how many tests failed.
int _report(List<String> names, Map<int, _Result> results) {
  final failed = results.entries.where((e) => !e.value.passed).toList();
  for (final e in failed) {
    stdout
      ..writeln('\n✗ ${names[e.key]}')
      ..writeln(e.value.output ?? '')
      ..writeln(e.value.errors.join('\n'));
  }
  return failed.length;
}

class _Options {
  _Options({
    required this.workers,
    required this.asserts,
    required this.dartFlags,
    required this.name,
    required this.forceCompile,
    required this.watch,
    required this.allTests,
    required this.excludes,
    required this.freshWorkerPerTest,
    required this.checkStaticState,
    required this.verbose,
  });

  factory _Options.parse(List<String> args) {
    String? value(String name) {
      final prefix = '--$name=';
      for (final arg in args) {
        if (arg.startsWith(prefix)) {
          return arg.substring(prefix.length);
        }
      }
      return null;
    }

    final watch = args.contains('--watch');
    final defaultWorkers = watch ? 4 : Platform.numberOfProcessors - 1;
    return _Options(
      workers: int.tryParse(value('workers') ?? '') ?? defaultWorkers,
      asserts: !args.contains('--no-asserts'),
      dartFlags: value('dart-flags'),
      name: value('name'),
      forceCompile: args.contains('--force-compile'),
      watch: watch,
      allTests: args.contains('--all'),
      freshWorkerPerTest: args.contains('--fresh-worker-per-test'),
      checkStaticState: args.contains('--check-static-state'),
      verbose: args.contains('--verbose'),
      // robot_kit_test.dart mixes robotTest with testWidgets, which needs a
      // different binding than the one robotTest installs in the worker.
      excludes: {'test/robot/robot_kit_test.dart', ...?value('exclude')?.split(',')},
    );
  }

  final int workers;
  final bool asserts;
  final String? dartFlags;
  final String? name;
  final bool forceCompile;
  final bool watch;

  /// All test files instead of only files with robot tests.
  final bool allTests;
  final Set<String> excludes;

  /// Experiment: a new flutter_tester per test, isolated like a fresh
  /// isolate per test would be.
  final bool freshWorkerPerTest;

  final bool checkStaticState;

  final bool verbose;

  bool get vmService => watch || checkStaticState;

  String get dillSuffix => asserts ? '' : '_noasserts';
}

class _FlutterSdk {
  _FlutterSdk(this.root);

  factory _FlutterSdk.locate() {
    final flutterRoot = Platform.environment['FLUTTER_ROOT'];
    if (flutterRoot != null) {
      return _FlutterSdk(flutterRoot);
    }
    // puro pins the project's Flutter version in .puro.json.
    final env = (jsonDecode(File('.puro.json').readAsStringSync()) as Map)['env'] as String;
    return _FlutterSdk('${Platform.environment['HOME']}/.puro/envs/$env/flutter');
  }

  final String root;

  String get cache => '$root/bin/cache';
  String get engine => '$cache/artifacts/engine/darwin-x64';
  String get tester => '$engine/flutter_tester';
  String get icu => '$engine/icudtl.dat';
  String get aotRuntime => '$cache/dart-sdk/bin/dartaotruntime';
  String get frontendServer => '$cache/dart-sdk/bin/snapshots/frontend_server_aot.dart.snapshot';
  String get patchedSdk => '$cache/artifacts/engine/common/flutter_patched_sdk/';
}

/// Writes the entrypoint that imports the selected test files.
///
/// Every file becomes a group named after its path, with a golden comparator
/// relative to that file, as `flutter test` sets up per file.
File _writeEntry(_Options options) {
  final testFiles =
      Directory('test')
          .listSync(recursive: true)
          .whereType<File>()
          .map((f) => f.path)
          .where((p) => p.endsWith('_test.dart'))
          .where((p) => !options.excludes.contains(p))
          .where((p) => options.allTests || File(p).readAsStringSync().contains('robotTest('))
          .toList()
        ..sort();
  final config = File('test/flutter_test_config.dart');
  final buffer = StringBuffer()
    ..writeln('// GENERATED by tool/robot_runner.dart')
    ..writeln("import 'package:flutter_test/flutter_test.dart';")
    ..writeln("import '../../test/robot/runner/robot_worker.dart';");
  if (config.existsSync()) {
    buffer.writeln("import '../../test/flutter_test_config.dart' as config;");
  }
  for (var i = 0; i < testFiles.length; i++) {
    buffer.writeln("import '../../${testFiles[i]}' as t$i;");
  }
  buffer.writeln('Future<void> _main() async {');
  for (var i = 0; i < testFiles.length; i++) {
    final uri = File(testFiles[i]).absolute.uri;
    buffer
      ..writeln("  group('${testFiles[i].substring('test/'.length)}', () {")
      ..writeln("    setUp(() => goldenFileComparator = LocalFileComparator(Uri.parse('$uri')));")
      ..writeln('    t$i.main();')
      ..writeln('  });');
  }
  final testExecutable = config.existsSync() ? 'config.testExecutable' : '(main) => main()';
  buffer
    ..writeln('}')
    ..writeln('Future<void> main() => runRobotWorker(_main, $testExecutable);');
  final entry = File('$_outDir/entry.dart');
  final content = buffer.toString();
  entry.parent.createSync(recursive: true);
  if (!entry.existsSync() || entry.readAsStringSync() != content) {
    entry.writeAsStringSync(content);
  }
  return entry;
}

/// Paths, sizes and modification times of every compile input.
///
/// shortcut: misses changes to assets in build/unit_test_assets, which
/// `flutter test` regenerates; run `flutter test` once after asset changes.
String _fingerprint() {
  final inputs = <String>[];
  for (final dir in ['lib', 'test']) {
    for (final entity in Directory(dir).listSync(recursive: true)) {
      if (entity is File && entity.path.endsWith('.dart')) {
        final stat = entity.statSync();
        inputs.add('${entity.path}:${stat.size}:${stat.modified.microsecondsSinceEpoch}');
      }
    }
  }
  for (final path in ['pubspec.lock', '.dart_tool/package_config.json']) {
    final stat = File(path).statSync();
    inputs.add('$path:${stat.size}:${stat.modified.microsecondsSinceEpoch}');
  }
  inputs.sort();
  return inputs.join('\n');
}

/// The incremental frontend server, kept alive across recompiles.
class _FrontendServer {
  _FrontendServer._(this._process) {
    _process.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen(_onLine);
    _process.stderr.transform(utf8.decoder).listen(_output.write);
  }

  static Future<_FrontendServer> start(_FlutterSdk sdk, File dill, _Options options) async {
    final process = await Process.start(sdk.aotRuntime, [
      sdk.frontendServer,
      '--sdk-root',
      sdk.patchedSdk,
      '--target=flutter',
      '--incremental',
      '--no-print-incremental-dependencies',
      '-Ddart.vm.profile=false',
      '-Ddart.vm.product=false',
      if (options.asserts) '--enable-asserts',
      '--track-widget-creation',
      '--packages',
      '.dart_tool/package_config.json',
      '--output-dill',
      dill.path,
      if (dill.existsSync()) ...['--initialize-from-dill', dill.path],
    ]);
    return _FrontendServer._(process);
  }

  final Process _process;
  final _output = StringBuffer();
  String? _boundary;
  Completer<String?>? _result;

  void _onLine(String line) {
    if (_boundary == null && line.startsWith('result ')) {
      _boundary = line.substring('result '.length);
      return;
    }
    final boundary = _boundary;
    if (boundary != null && line.startsWith('$boundary ')) {
      // "<boundary> <output dill> <error count>"
      final parts = line.split(' ');
      final errors = int.tryParse(parts.last) ?? 1;
      _boundary = null;
      _result?.complete(errors == 0 ? parts[1] : null);
      return;
    }
    _output.writeln(line);
  }

  /// Full compile, returns the written dill.
  Future<String> compile(File entry) async {
    _output.clear();
    final result = _result = Completer();
    _process.stdin.writeln('compile ${entry.absolute.uri}');
    final dill = await result.future;
    if (dill == null) {
      stderr.writeln(_output);
      throw StateError('Compilation failed');
    }
    accept();
    return dill;
  }

  /// Compiles only [invalidated], returns the delta dill or null on errors.
  Future<String?> recompile(File entry, List<Uri> invalidated) async {
    _output.clear();
    final result = _result = Completer();
    const key = 'robot-runner-recompile';
    _process.stdin
      ..writeln('recompile ${entry.absolute.uri} $key')
      ..writeAll(invalidated.map((u) => '$u\n'))
      ..writeln(key);
    final dill = await result.future;
    if (dill == null) {
      stdout.writeln(_output);
      reject();
    }
    return dill;
  }

  void accept() => _process.stdin.writeln('accept');

  void reject() => _process.stdin.writeln('reject');

  Future<void> quit() async {
    _process.stdin.writeln('quit');
    await _process.exitCode;
  }
}

class _Result {
  _Result(this.ms, this.errors, this.output, {this.isolationDependent = false});

  final int ms;
  final List<String> errors;
  final String? output;

  /// Failed in a shared worker, passed alone in a fresh one.
  final bool isolationDependent;

  bool get passed => errors.isEmpty;
}

/// Warm workers that pull tests from a shared queue.
class _WorkerPool {
  _WorkerPool(this._sdk, this._dill, this._options);

  final _FlutterSdk _sdk;
  final File _dill;
  final _Options _options;
  final List<_Worker> _workers = [];
  int _nextId = 0;

  Map<String, int> _timings = {};
  File get _timingsFile => File('$_outDir/timings.json');

  Future<List<String>> start() async {
    if (_timingsFile.existsSync()) {
      _timings = (jsonDecode(_timingsFile.readAsStringSync()) as Map).cast<String, int>();
    }
    _workers.addAll(await Future.wait([for (var i = 0; i < _options.workers; i++) _spawn()]));
    final names = await Future.wait(_workers.map((w) => w.ready));
    if (_options.checkStaticState) {
      _staticFields = await _workers.first.indexStaticFields(_scope);
      final snapshots = await Future.wait(_workers.map((w) => w.captureStaticState(_staticFields!)));
      _baselines.addAll({for (var i = 0; i < _workers.length; i++) _workers[i]: snapshots[i]});
    }
    return names.first;
  }

  Future<_Worker> _spawn() => _Worker.start(_nextId++, _sdk, _dill, _options);

  Future<Map<int, _Result>> runAll(List<String> names, String? filter) async {
    final queue = [
      for (var i = 0; i < names.length; i++)
        if (filter == null || names[i].contains(filter)) i,
    ]..sort((a, b) => (_timings[names[b]] ?? 1 << 20).compareTo(_timings[names[a]] ?? 1 << 20));
    final results = <int, _Result>{};
    var next = 0;
    Future<void> drive(int slot) async {
      while (next < queue.length) {
        final index = queue[next++];
        final worker = _workers[slot];
        final result = await worker
            .run(index)
            .timeout(
              _hardTimeout,
              onTimeout: () => _Result(_hardTimeout.inMilliseconds, ['hard timeout after $_hardTimeout'], worker.log),
            );
        results[index] = result;
        stdout.write(result.passed ? '.' : 'F');
        if (!worker.isIdle || _options.freshWorkerPerTest) {
          // Hung or crashed: replace the worker. The test already failed.
          worker.kill();
          final replacement = _workers[slot] = await _spawn();
          await replacement.ready;
        }
      }
    }

    await Future.wait([for (var slot = 0; slot < _workers.length; slot++) drive(slot)]);
    stdout.writeln();

    // Workers share an isolate across tests and run them longest first, not
    // in file order. A test that only passes in a fresh worker depends on
    // state another test left behind, or on the order of its file.
    final failed = [
      for (final e in results.entries)
        if (!e.value.passed) e.key,
    ];
    if (failed.isNotEmpty && failed.length <= 20) {
      await Future.wait([
        for (final index in failed)
          () async {
            // Like flutter test: a fresh isolate that runs the file's tests in
            // declaration order, up to the failed one.
            final file = names[index].split(' ').first;
            final fresh = await _spawn();
            await fresh.ready;
            var retry = _Result(0, ['not retried'], null);
            for (var i = 0; i <= index; i++) {
              if (i != index && names[i].split(' ').first != file) {
                continue;
              }
              retry = await fresh
                  .run(i)
                  .timeout(
                    _hardTimeout,
                    onTimeout: () => _Result(_hardTimeout.inMilliseconds, ['hard timeout'], fresh.log),
                  );
            }
            fresh.kill();
            if (retry.passed) {
              results[index] = _Result(retry.ms, const [], null, isolationDependent: true);
            }
          }(),
      ]);
      final dependent = [
        for (final e in results.entries)
          if (e.value.isolationDependent) names[e.key],
      ];
      for (final name in dependent) {
        stdout.writeln('⚠ passes only after the earlier tests of its file, in a fresh worker: $name');
      }
      if (dependent.isNotEmpty && !_options.checkStaticState) {
        stdout.writeln('  --check-static-state lists static fields the tests changed.');
      }
    }
    _timings = {..._timings, for (final e in results.entries) names[e.key]: e.value.ms};
    _timingsFile.writeAsStringSync(jsonEncode(_timings));
    return results;
  }

  /// Reloads [delta] into every worker. False when a worker rejected it.
  Future<bool> hotReload(String delta) async {
    final reports = await Future.wait(_workers.map((w) => w.reload(delta)));
    return reports.every((ok) => ok);
  }

  Future<List<String>> redeclare() async {
    final names = await Future.wait(_workers.map((w) => w.redeclare()));
    return names.first;
  }

  final LibraryScope _scope = LibraryScope.project();
  StaticFieldIndex? _staticFields;
  final Map<_Worker, StaticStateSnapshot> _baselines = {};

  /// Static fields that changed in any worker since it became ready.
  ///
  /// Workers that replaced a crashed one have no baseline and are skipped.
  Future<List<StaticChange>> staticStateChanges() async {
    final byField = <StaticField, StaticChange>{};
    for (final worker in _workers) {
      final baseline = _baselines[worker];
      if (baseline == null) {
        continue;
      }
      final now = await worker.captureStaticState(_staticFields!);
      for (final change in now.diff(baseline)) {
        byField.putIfAbsent(change.field, () => change);
      }
    }
    return byField.values.toList()..sort((a, b) => a.field.qualifiedName.compareTo(b.field.qualifiedName));
  }

  Future<void> exit() => Future.wait(_workers.map((w) => w.exit()));
}

class _Worker {
  _Worker._(this.id, this._process, {required bool vmService}) {
    _process.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen(_onLine);
    _process.stderr.transform(utf8.decoder).listen(_log.write);
    _process.exitCode.then((code) {
      _exited = true;
      if (!_ready.isCompleted) {
        _ready.completeError(StateError('worker $id exited with $code before ready:\n$_log'));
      }
      _current?.complete(_Result(0, ['worker $id exited with $code'], _log.toString()));
      _current = null;
      if (!_bye.isCompleted) {
        _bye.complete();
      }
    });
    if (!vmService) {
      _vmServiceUri.complete(null);
    }
  }

  static Future<_Worker> start(int id, _FlutterSdk sdk, File dill, _Options options) async {
    final vmService = options.vmService;
    final process = await Process.start(
      sdk.tester,
      [
        if (vmService) ...['--vm-service-port=0', '--disable-service-auth-codes'] else '--disable-vm-service',
        '--icu-data-file-path=${sdk.icu}',
        if (options.asserts) '--enable-checked-mode',
        '--verify-entry-points',
        '--enable-software-rendering',
        '--skia-deterministic-rendering',
        '--non-interactive',
        '--use-test-fonts',
        '--disable-asset-fonts',
        if (options.dartFlags != null) '--dart-flags=${options.dartFlags}',
        '--packages=.dart_tool/package_config.json',
        '--flutter-assets-dir=build/unit_test_assets',
        dill.path,
      ],
      environment: {
        'FLUTTER_TEST': 'true',
        'APP_NAME': 'my_app',
        'UNIT_TEST_ASSETS': 'build/unit_test_assets',
      },
    );
    return _Worker._(id, process, vmService: vmService);
  }

  final int id;
  final Process _process;
  final _ready = Completer<List<String>>();
  Completer<List<String>>? _redeclared;
  Completer<_Result>? _current;
  final _bye = Completer<void>();
  final _log = StringBuffer();
  final _vmServiceUri = Completer<Uri?>();
  vm.VmService? _service;
  bool _exited = false;

  Future<List<String>> get ready => _ready.future;

  bool get isIdle => _current == null && !_exited;

  String get log => _log.toString();

  void _onLine(String line) {
    final start = line.indexOf(_protocolPrefix);
    if (start < 0) {
      const marker = 'The Dart VM service is listening on ';
      final at = line.indexOf(marker);
      if (at >= 0 && !_vmServiceUri.isCompleted) {
        final http = Uri.parse(line.substring(at + marker.length).trim());
        _vmServiceUri.complete(http.replace(scheme: 'ws', path: '${http.path}ws'));
      }
      if (_log.length < 200000) {
        _log.writeln(line);
      }
      return;
    }
    final message = line.substring(start + _protocolPrefix.length);
    final space = message.indexOf(' ');
    final type = message.substring(0, space);
    final payload = jsonDecode(message.substring(space + 1));
    switch (type) {
      case 'READY':
        final names = (payload as List).cast<String>();
        final redeclared = _redeclared;
        if (redeclared != null) {
          _redeclared = null;
          redeclared.complete(names);
        } else if (!_ready.isCompleted) {
          _ready.complete(names);
        }
      case 'RESULT':
        final map = payload as Map;
        final current = _current;
        _current = null;
        current?.complete(
          _Result(
            map['ms'] as int,
            (map['errors'] as List).cast<String>(),
            map['output'] as String?,
          ),
        );
      case 'BYE':
        if (!_bye.isCompleted) {
          _bye.complete();
        }
    }
  }

  Future<_Result> run(int index) {
    final completer = _current = Completer<_Result>();
    _log.clear();
    _process.stdin.writeln('RUN $index');
    return completer.future;
  }

  Future<vm.VmService> _connect() async {
    final uri = await _vmServiceUri.future;
    if (uri == null) {
      throw StateError('worker $id runs without VM service');
    }
    return _service ??= await vm_io.vmServiceConnectUri(uri.toString());
  }

  Future<String> _isolateId() async {
    final isolates = (await (await _connect()).getVM()).isolates!;
    return isolates.first.id!;
  }

  Future<StaticFieldIndex> indexStaticFields(LibraryScope scope) async {
    return StaticFieldIndex.build(await _connect(), await _isolateId(), scope: scope);
  }

  Future<StaticStateSnapshot> captureStaticState(StaticFieldIndex index) async {
    return StaticStateSnapshot.read(await _connect(), await _isolateId(), index);
  }

  Future<bool> reload(String delta) async {
    final service = await _connect();
    final isolates = (await service.getVM()).isolates ?? [];
    for (final isolate in isolates) {
      final report = await service.reloadSources(isolate.id!, rootLibUri: File(delta).absolute.uri.toString());
      if (report.success != true) {
        stdout.writeln('worker $id: reload failed ${report.json}');
        return false;
      }
    }
    return true;
  }

  Future<List<String>> redeclare() {
    final completer = _redeclared = Completer<List<String>>();
    _process.stdin.writeln('REDECLARE');
    return completer.future;
  }

  void kill() => _process.kill(ProcessSignal.sigkill);

  Future<void> exit() async {
    if (_exited) {
      return;
    }
    _process.stdin.writeln('EXIT');
    await _bye.future.timeout(const Duration(seconds: 10), onTimeout: kill);
    await _service?.dispose();
  }
}

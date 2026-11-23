// ignore_for_file: implementation_imports
import 'dart:async';
import 'dart:convert';
import 'dart:io';

// The src imports work on test_api versions whose backend.dart does not
// export Declarer, Group and Test yet.
import 'package:test_api/src/backend/declarer.dart';
import 'package:test_api/src/backend/group.dart';
import 'package:test_api/src/backend/operating_system.dart';
import 'package:test_api/src/backend/runtime.dart';
import 'package:test_api/src/backend/suite.dart';
import 'package:test_api/src/backend/suite_platform.dart';
import 'package:test_api/src/backend/test.dart';

/// Prefix of every protocol line on stdout, so engine and app output can't
/// be confused with it.
const String protocolPrefix = '\u0001SHUTTLE ';

/// Runs inside a `flutter_tester` process, started by `bin/shuttle.dart`.
///
/// Declares all tests once, then runs the test indices the coordinator sends
/// on stdin, one at a time, in this warm process:
///
/// - stdin: `RUN <index>`, `REDECLARE` (after a hot reload) or `EXIT`
/// - stdout: `READY <json>` with name and declaration of each test and the
///   files that need another binding, `RESULT <json>`
///
/// Output a test prints is captured and only reported when the test fails.
Future<void> runWorker(
  Future<void> Function() testMain,
  Future<void> Function(Future<void> Function() testMain) testExecutable,
) {
  // The binding reports a failure after the test completed, outside the
  // test's zone. Unhandled, that error would kill the flutter_tester process.
  final done = Completer<void>();
  runZonedGuarded(() => _runWorker(testMain, testExecutable).then(done.complete), (error, stack) {
    final errors = _currentErrors;
    if (errors != null) {
      errors.add('$error\n$stack');
    } else {
      stderr.writeln('Uncaught outside a test: $error\n$stack');
    }
  });
  return done.future;
}

/// Tests for other platforms, like `@TestOn('browser')`, are left out like
/// `flutter test` does.
final _platform = SuitePlatform(Runtime.vm, os: OperatingSystem.findByIoName(Platform.operatingSystem));

/// Errors of the test that runs right now.
List<String>? _currentErrors;

/// The test files this worker declares, from `SHUTTLE_FILES`, one per line.
/// All files without it.
final Set<String>? _ownFiles = Platform.environment['SHUTTLE_FILES']?.split('\n').toSet();

/// Files whose tests need another test binding than the one an earlier file
/// installed. Their tests run in other workers.
final Set<String> _otherBinding = {};

/// Test files that use the Flutter test binding, by what they declare.
final Set<String> _bindingFiles = {};

final _bindingInSource = RegExp('testWidgets|WidgetTester|TestWidgetsFlutterBinding|ensureInitialized');
final Map<String, bool> _usesBinding = {};

/// Whether the test file at [path] uses the Flutter test binding. flutter
/// test runs every file in an isolate of its own, so only a file that
/// installs the binding gets its mocked HTTP client. A worker keeps one
/// binding for all files. Any doubt counts as using it, so a widget test
/// never reaches the real network.
bool _fileUsesBinding(String path) {
  return _usesBinding[path] ??= () {
    if (_bindingFiles.contains(path)) {
      return true;
    }
    final source = File('test/$path');
    return !source.existsSync() || _bindingInSource.hasMatch(source.readAsStringSync());
  }();
}

/// Creates real HTTP clients, as without any override.
class _RealHttp extends HttpOverrides {}

/// Whether this worker declares the test file at [path].
bool ownsFile(String path) => _ownFiles?.contains(path) ?? true;

/// Declares the tests of the test file at [path] in a group named after it.
///
/// A worker has one test binding, the first file that installs one decides.
/// A file that installs another one is left out and reported to the runner.
///
/// [testOn] is the platform selector of the file's `@TestOn` annotation.
void declareFile(String path, void Function() declare, {String? testOn}) {
  if (!ownsFile(path)) {
    return;
  }
  Declarer.current!.group(path, () {
    try {
      declare();
    } on Object catch (error) {
      if (!'$error'.contains('Binding is already initialized')) {
        rethrow;
      }
      _otherBinding.add(path);
    }
  }, testOn: testOn);
}

Future<void> _runWorker(
  Future<void> Function() testMain,
  Future<void> Function(Future<void> Function() testMain) testExecutable,
) async {
  final tests = <({Test test, List<Group> groups})>[];

  // Only the first worker of a pool reports where the tests are, the runner
  // takes the declarations from it. Collecting a trace for every test makes
  // up most of a worker's start.
  var locate = Platform.environment['SHUTTLE_LOCATE'] != 'false';

  // Called again after a hot reload, so the tests run the reloaded code.
  Future<Suite> declare() async {
    // The traces locate each test in its file for the reports.
    final declarer = Declarer(collectTraces: locate);
    _otherBinding.clear();
    await declarer.declare(() => testExecutable(testMain));
    final suite = Suite(declarer.build(), SuitePlatform(Runtime.vm));
    tests.clear();
    void collect(Group group, List<Group> parents) {
      final groups = [...parents, group];
      for (final entry in group.entries) {
        if (entry is Group) {
          collect(entry, groups);
          continue;
        }
        if (entry is! Test) {
          continue;
        }
        // groups[1] is the group of the file, see declareFile.
        if (_otherBinding.contains(groups.elementAtOrNull(1)?.name)) {
          continue;
        }
        if (!entry.metadata.testOn.evaluate(_platform)) {
          continue;
        }
        // testWidgets declares its tests with the binding's fixed timeout,
        // a plain test scales the default one.
        final file = groups.elementAtOrNull(1)?.name;
        final hasFixedTimeout = entry.metadata.timeout.scaleFactor == null;
        if (file != null && hasFixedTimeout) {
          _bindingFiles.add(file);
        }
        tests.add((test: entry, groups: groups));
      }
    }

    collect(suite.group, const []);
    return suite;
  }

  var suite = await declare();

  final setUpAllDone = <Group>{};
  final tearDownAlls = <({Test test, List<Group> groups})>[];

  Future<List<String>> runLiveTest(Test test, List<Group> groups, StringBuffer output) async {
    final liveTest = test.load(suite, groups: groups);
    final errors = <String>[];
    liveTest.onMessage.listen((message) => output.writeln(message.text));
    liveTest.onError.listen((error) => errors.add('${error.error}\n${error.stackTrace}'));
    await liveTest.run();
    await liveTest.close();
    if (liveTest.state.result.isPassing) {
      return const [];
    }
    return errors.isEmpty ? ['failed without error (${liveTest.state.result})'] : errors;
  }

  Future<List<String>> runLive(Test test, List<Group> groups, StringBuffer output) async {
    final file = groups.elementAtOrNull(1)?.name;
    // The binding mocks HTTP for every file once it is installed.
    final isMocked = HttpOverrides.current != null;
    if (isMocked && file != null) {
      if (!_fileUsesBinding(file)) {
        return HttpOverrides.runWithHttpOverrides(() => runLiveTest(test, groups, output), _RealHttp());
      }
    }
    return runLiveTest(test, groups, output);
  }

  void send(String type, Object payload) {
    stdout.writeln('$protocolPrefix$type ${jsonEncode(payload)}');
  }

  send('READY', {
    'tests': [
      for (final t in tests)
        if (locate) _describe(t.test) else {'name': t.test.name},
    ],
    'otherBinding': _otherBinding.toList(),
  });

  await for (final line in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    if (line == 'EXIT') {
      break;
    }
    if (line == 'REDECLARE') {
      // Any worker can be the first after a replacement.
      locate = true;
      suite = await declare();
      setUpAllDone.clear();
      send('READY', {
        'tests': [for (final t in tests) _describe(t.test)],
        'otherBinding': _otherBinding.toList(),
      });
      continue;
    }
    if (!line.startsWith('RUN ')) {
      continue;
    }
    final index = int.parse(line.substring(4));
    final (:test, :groups) = tests[index];
    if (test.metadata.skip) {
      send('RESULT', {'index': index, 'ms': 0, 'errors': const <String>[], 'skipped': true});
      continue;
    }
    final output = StringBuffer();
    final stopwatch = Stopwatch()..start();
    final errors = _currentErrors = <String>[];
    for (var i = 0; i < groups.length; i++) {
      final group = groups[i];
      if (!setUpAllDone.add(group)) {
        continue;
      }
      final setUpAll = group.setUpAll;
      if (setUpAll != null) {
        errors.addAll(await runLive(setUpAll, groups.sublist(0, i + 1), output));
      }
      final tearDownAll = group.tearDownAll;
      if (tearDownAll != null) {
        tearDownAlls.add((test: tearDownAll, groups: groups.sublist(0, i + 1)));
      }
    }
    if (errors.isEmpty) {
      errors.addAll(await runLive(test, groups, output));
    }
    // Failures the binding reports right after the test.
    await Future<void>.delayed(Duration.zero);
    _currentErrors = null;
    send('RESULT', {
      'index': index,
      'ms': stopwatch.elapsedMilliseconds,
      'errors': errors,
      if (errors.isNotEmpty) 'output': output.toString(),
    });
  }

  for (final (:test, :groups) in tearDownAlls.reversed) {
    await runLive(test, groups, StringBuffer());
  }
  send('BYE', const {});
  exit(0);
}

/// The name of [test] and where its file declares it.
///
/// The entrypoint wraps every file in a group named after its path, so the
/// file is the first word of the name. The declaration is the first frame
/// of the declaring stack trace in that file.
Map<String, Object?> _describe(Test test) {
  final file = test.name.split(' ').first;
  final frames = test.trace?.frames ?? const [];
  final declaration = frames.where((it) => it.uri.path.endsWith('/test/$file')).firstOrNull;
  return {
    'name': test.name,
    if (declaration != null) ...{
      'url': declaration.uri.toString(),
      'line': declaration.line,
      'column': declaration.column,
    },
  };
}

// ignore_for_file: implementation_imports
import 'dart:async';
import 'dart:convert';
import 'dart:io';

// The src imports work on test_api versions whose backend.dart does not
// export Declarer, Group and Test yet.
import 'package:test_api/src/backend/declarer.dart';
import 'package:test_api/src/backend/group.dart';
import 'package:test_api/src/backend/runtime.dart';
import 'package:test_api/src/backend/suite.dart';
import 'package:test_api/src/backend/suite_platform.dart';
import 'package:test_api/src/backend/test.dart';

/// Prefix of every protocol line on stdout, so engine and app output can't
/// be confused with it.
const String robotProtocolPrefix = '\u0001ROBOT ';

/// Runs inside a `flutter_tester` process, started by `bin/robot_runner.dart`.
///
/// Declares all tests once, then runs the test indices the coordinator sends
/// on stdin, one at a time, in this warm process:
///
/// - stdin: `RUN <index>`, `REDECLARE` (after a hot reload) or `EXIT`
/// - stdout: `READY <json tests>` with name and declaration of each test,
///   `RESULT <json>`
///
/// Output a test prints is captured and only reported when the test fails.
Future<void> runRobotWorker(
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

/// Errors of the test that runs right now.
List<String>? _currentErrors;

Future<void> _runWorker(
  Future<void> Function() testMain,
  Future<void> Function(Future<void> Function() testMain) testExecutable,
) async {
  final tests = <({Test test, List<Group> groups})>[];

  // Called again after a hot reload, so the tests run the reloaded code.
  Future<Suite> declare() async {
    // The traces locate each test in its file for the reports.
    final declarer = Declarer(collectTraces: true);
    await declarer.declare(() => testExecutable(testMain));
    final suite = Suite(declarer.build(), SuitePlatform(Runtime.vm));
    tests.clear();
    void collect(Group group, List<Group> parents) {
      final groups = [...parents, group];
      for (final entry in group.entries) {
        if (entry is Group) {
          collect(entry, groups);
        } else if (entry is Test) {
          tests.add((test: entry, groups: groups));
        }
      }
    }

    collect(suite.group, const []);
    return suite;
  }

  var suite = await declare();

  final setUpAllDone = <Group>{};
  final tearDownAlls = <({Test test, List<Group> groups})>[];

  Future<List<String>> runLive(Test test, List<Group> groups, StringBuffer output) async {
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

  void send(String type, Object payload) {
    stdout.writeln('$robotProtocolPrefix$type ${jsonEncode(payload)}');
  }

  send('READY', [for (final t in tests) _describe(t.test)]);

  await for (final line in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    if (line == 'EXIT') {
      break;
    }
    if (line == 'REDECLARE') {
      suite = await declare();
      setUpAllDone.clear();
      send('READY', [for (final t in tests) _describe(t.test)]);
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

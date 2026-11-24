// ignore_for_file: implementation_imports
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:boolean_selector/boolean_selector.dart';
import 'package:test_api/scaffolding.dart' show Timeout;
// The src imports work on test_api versions whose backend.dart does not
// export Declarer, Group and Test yet.
import 'package:test_api/src/backend/declarer.dart';
import 'package:test_api/src/backend/group.dart';
import 'package:test_api/src/backend/metadata.dart';
import 'package:test_api/src/backend/operating_system.dart';
import 'package:test_api/src/backend/platform_selector.dart';
import 'package:test_api/src/backend/runtime.dart';
import 'package:test_api/src/backend/suite.dart';
import 'package:test_api/src/backend/suite_platform.dart';
import 'package:test_api/src/backend/test.dart';

// Copied next to this file into the project, which has no shuttle package.
// ignore: always_use_package_imports
import 'hybrid.dart';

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

/// `SHUTTLE_PROFILE` keeps the output of passing tests too.
final bool _profiling = Platform.environment.containsKey('SHUTTLE_PROFILE');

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

// Only the first worker of a pool reports where the tests are, the runner
// takes the declarations from it. Collecting a trace for every test makes
// up most of a worker's start.
var _locate = Platform.environment['SHUTTLE_LOCATE'] != 'false';

/// The root group of every declared file.
final List<Group> _fileGroups = [];

/// The path of every declared file, by its index in the file's tag.
final List<String> _filePaths = [];

/// Marks every group and test of a file with its index. The suite copies the
/// groups when it filters them for the platform, a tag survives that. Tags
/// have to be identifiers, so they can't hold the path itself.
const _fileTag = 'shuttleFile';

/// The test file of a test in [groups], the suite's root group first.
String? _fileOf(List<Group> groups) {
  final tags = groups.elementAtOrNull(1)?.metadata.tags ?? const <String>{};
  final tag = tags.where((it) => it.startsWith(_fileTag)).firstOrNull;
  if (tag == null) {
    return null;
  }
  return _filePaths[int.parse(tag.substring(_fileTag.length))];
}

/// The parts of the project's dart_test.yaml that apply to every file, from
/// `SHUTTLE_TEST_CONFIG`: a timeout, a platform selector and per tag a skip
/// and a timeout.
final Metadata _config = () {
  final json = Platform.environment['SHUTTLE_TEST_CONFIG'];
  if (json == null) {
    return Metadata();
  }
  final config = jsonDecode(json) as Map<String, dynamic>;
  Metadata parse(Map<String, dynamic> section) {
    final skip = section['skip'];
    final timeout = section['timeout'] as String?;
    final testOn = section['test_on'] as String?;
    return Metadata(
      timeout: timeout == null ? null : Timeout.parse(timeout),
      testOn: testOn == null ? null : PlatformSelector.parse(testOn),
      skip: skip == null ? null : skip != false,
      skipReason: skip is String ? skip : null,
    );
  }

  final tags = (config['tags'] as Map<String, dynamic>?) ?? const {};
  return parse(config).merge(
    Metadata(
      forTag: {
        for (final MapEntry(:key, :value) in tags.entries)
          BooleanSelector.parse(key): parse((value as Map<String, dynamic>?) ?? const {}),
      },
    ),
  );
}();

/// Declares the tests of the test file at [path] in a group named after it.
///
/// Every file gets a declarer of its own, as with dart test, so its main can
/// be async and declare tests after an await, and a flutter_test_config's
/// setUp only applies to the file it wraps.
///
/// A worker has one test binding, the first file that installs one decides.
/// A file that installs another one is left out and reported to the runner.
/// The worker that finds out installs the default binding first, see
/// `SHUTTLE_DEFAULT_BINDING`, as a file that asks for the default one gets any
/// installed binding without complaint, so only a file that wants another one
/// can tell.
///
/// [testOn], [timeout], [skip] and [tags] come from the file's library
/// annotations, the project's dart_test.yaml applies below them.
Future<void> declareFile(
  String path,
  Future<void> Function() declare, {
  String? testOn,
  Timeout? timeout,
  Object? skip,
  List<String> tags = const [],
}) async {
  if (!ownsFile(path)) {
    return;
  }
  final declarer = Declarer(
    collectTraces: _locate,
    metadata: _config.merge(
      Metadata(
        testOn: testOn == null ? null : PlatformSelector.parse(testOn),
        timeout: timeout,
        skip: skip == null ? null : skip != false,
        skipReason: skip is String ? skip : null,
        tags: [...tags, '$_fileTag${_filePaths.length}'],
      ),
    ),
  );
  try {
    await declarer.declare(() => runZoned(declare, zoneValues: {#test.declarer: _RecordingDeclarer(declarer, path)}));
  } on Object catch (error) {
    if (!'$error'.contains('Binding is already initialized')) {
      rethrow;
    }
    _otherBinding.add(path);
    return;
  }
  _filePaths.add(path);
  _fileGroups.add(declarer.build());
}

/// The files that take down after their last test what they set up, with a
/// `tearDownAll` or with an `addTearDown` in a `setUpAll`. What is taken
/// down is a resource, like a database, that only one worker should start.
final _tearingDown = <String>{};

/// Passes the declarations of the file at [_file] on to [_declarer], and
/// records which files tear down, which the declarer keeps to itself.
///
/// It forwards by name, so it fits every version of test_api, whose
/// declarer gained parameters over time.
class _RecordingDeclarer implements Declarer {
  _RecordingDeclarer(this._declarer, this._file);

  final Declarer _declarer;
  final String _file;

  /// [body] with this recorder as the declarer that `test`, `group` and
  /// `addTearDown` find, around the declarer the zone has by then.
  dynamic Function() _recording(Function body, {required bool around}) {
    return () {
      final recorder = around ? _RecordingDeclarer(Declarer.current!, _file) : this;
      return runZoned(() => (body as dynamic)(), zoneValues: {#test.declarer: recorder});
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    final arguments = [...invocation.positionalArguments];
    final Function member;
    switch (invocation.memberName) {
      case #test:
        member = _declarer.test;
      case #group:
        member = _declarer.group;
        // The group declares into a declarer of its own.
        arguments[1] = _recording(arguments[1] as Function, around: true);
      case #setUp:
        member = _declarer.setUp;
      case #tearDown:
        member = _declarer.tearDown;
      case #setUpAll:
        member = _declarer.setUpAll;
        // An addTearDown in it goes to the current declarer.
        arguments[0] = _recording(arguments[0] as Function, around: false);
      case #tearDownAll:
        member = _declarer.tearDownAll;
        _tearingDown.add(_file);
      case #addTearDownAll:
        member = _declarer.addTearDownAll;
        _tearingDown.add(_file);
      default:
        return super.noSuchMethod(invocation);
    }
    return Function.apply(member, arguments, invocation.namedArguments);
  }
}

Future<void> _runWorker(
  Future<void> Function() testMain,
  Future<void> Function(Future<void> Function() testMain) testExecutable,
) async {
  final tests = <({Test test, List<Group> groups, String name})>[];

  // Called again after a hot reload, so the tests run the reloaded code.
  Future<Suite> declare() async {
    _otherBinding.clear();
    _fileGroups.clear();
    _filePaths.clear();
    await testExecutable(testMain);
    final suite = Suite(Group.root(List.of(_fileGroups)), SuitePlatform(Runtime.vm));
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
        final file = _fileOf(groups);
        if (_otherBinding.contains(file)) {
          continue;
        }
        if (!entry.metadata.testOn.evaluate(_platform)) {
          continue;
        }
        // testWidgets declares its tests with the binding's fixed timeout,
        // a plain test scales the default one.
        final hasFixedTimeout = entry.metadata.timeout.scaleFactor == null;
        if (file != null && hasFixedTimeout) {
          _bindingFiles.add(file);
        }
        // Each file declares its tests without its path, which leads the name.
        tests.add((test: entry, groups: groups, name: '$file ${entry.name}'));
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

  Future<List<String>> runLiveIn(String? file, Test test, List<Group> groups, StringBuffer output) async {
    // The binding mocks HTTP for every file once it is installed.
    final isMocked = HttpOverrides.current != null;
    if (isMocked && file != null) {
      if (!_fileUsesBinding(file)) {
        return HttpOverrides.runWithHttpOverrides(() => runLiveTest(test, groups, output), _RealHttp());
      }
    }
    return runLiveTest(test, groups, output);
  }

  Future<List<String>> runLive(Test test, List<Group> groups, StringBuffer output) async {
    final file = _fileOf(groups);
    hybridTestFile = file;
    return runZoned(
      () => runLiveIn(file, test, groups, output),
      zoneValues: {#test.runner.test_channel: hybridChannel},
    );
  }

  void send(String type, Object payload) {
    stdout.writeln('$protocolPrefix$type ${jsonEncode(payload)}');
  }

  send('READY', {
    'tests': [
      for (final t in tests)
        if (_locate) _describe(t.test, t.name) else {'name': t.name},
    ],
    'otherBinding': _otherBinding.toList(),
  });

  await for (final line in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    if (line == 'EXIT') {
      break;
    }
    if (line == 'REDECLARE') {
      // Any worker can be the first after a replacement.
      _locate = true;
      suite = await declare();
      setUpAllDone.clear();
      send('READY', {
        'tests': [for (final t in tests) _describe(t.test, t.name)],
        'otherBinding': _otherBinding.toList(),
      });
      continue;
    }
    if (!line.startsWith('RUN ')) {
      continue;
    }
    final index = int.parse(line.substring(4));
    final (:test, :groups, name: _) = tests[index];
    if (test.metadata.skip) {
      send('RESULT', {'index': index, 'ms': 0, 'errors': const <String>[], 'skipped': true});
      continue;
    }
    final output = StringBuffer();
    final cpuStart = _threadCpuMicros();
    final stopwatch = Stopwatch()..start();
    final errors = _currentErrors = <String>[];
    final setUpAllWatch = Stopwatch();
    for (var i = 0; i < groups.length; i++) {
      final group = groups[i];
      if (!setUpAllDone.add(group)) {
        continue;
      }
      final setUpAll = group.setUpAll;
      if (setUpAll != null) {
        setUpAllWatch.start();
        errors.addAll(await runLive(setUpAll, groups.sublist(0, i + 1), output));
        setUpAllWatch.stop();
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
      if (cpuStart != null) 'cpuMs': (_threadCpuMicros()! - cpuStart) ~/ 1000,
      if (_profiling) 'processCpuMs': _processCpuMicros() ~/ 1000,
      if (_profiling) 'at': DateTime.now().millisecondsSinceEpoch,
      'setUpAllMs': setUpAllWatch.elapsedMilliseconds,
      if (_tearingDown.contains(_fileOf(groups))) 'tearsDown': true,
      'errors': errors,
      if (errors.isNotEmpty || _profiling) 'output': output.toString(),
    });
  }

  for (final (:test, :groups) in tearDownAlls.reversed) {
    await runLive(test, groups, StringBuffer());
  }
  send('BYE', const {});
  exit(0);
}

/// The [name] of [test] and where its file declares it.
///
/// The file is the first word of the name. The declaration is the first
/// frame of the declaring stack trace in that file.
Map<String, Object?> _describe(Test test, String name) {
  final file = name.split(' ').first;
  final frames = test.trace?.frames ?? const [];
  final declaration = frames.where((it) => it.uri.path.endsWith('/test/$file')).firstOrNull;
  return {
    'name': name,
    if (declaration != null) ...{
      'url': declaration.uri.toString(),
      'line': declaration.line,
      'column': declaration.column,
    },
  };
}

/// Scratch memory for `clock_gettime` and `getrusage`, which write a few
/// 64 bit words.
final Pointer<Int64> _cpuTimeBuffer = DynamicLibrary.process()
    .lookupFunction<Pointer<Void> Function(IntPtr), Pointer<Void> Function(int)>('malloc')(256)
    .cast();

/// `clock_gettime`, on the systems where it has a clock for the CPU time of
/// a thread.
final int Function(int clock, Pointer<Int64> time)? _clockGettime = () {
  if (!Platform.isMacOS && !Platform.isLinux) {
    return null;
  }
  return DynamicLibrary.process()
      .lookupFunction<Int32 Function(Int32, Pointer<Int64>), int Function(int, Pointer<Int64>)>('clock_gettime');
}();

final int Function(int who, Pointer<Int64> usage) _getrusage = DynamicLibrary.process()
    .lookupFunction<Int32 Function(Int32, Pointer<Int64>), int Function(int, Pointer<Int64>)>('getrusage');

/// CPU time of the isolate's thread, which runs the tests, so a test that
/// waits in real time shows less of it than its wall time.
int? _threadCpuMicros() {
  final clockGettime = _clockGettime;
  if (clockGettime == null) {
    return null;
  }
  // CLOCK_THREAD_CPUTIME_ID, a timespec of seconds and nanoseconds.
  clockGettime(Platform.isMacOS ? 16 : 3, _cpuTimeBuffer);
  return _cpuTimeBuffer[0] * 1000000 + _cpuTimeBuffer[1] ~/ 1000;
}

/// CPU time of the whole process so far, all threads, for `SHUTTLE_PROFILE`.
int _processCpuMicros() {
  // RUSAGE_SELF. User and system time come first, as timevals of 64 bit
  // seconds and microseconds that take 32 bits on macOS.
  _getrusage(0, _cpuTimeBuffer);
  final buffer = _cpuTimeBuffer;
  return buffer[0] * 1000000 + (buffer[1] & 0xFFFFFFFF) + buffer[2] * 1000000 + (buffer[3] & 0xFFFFFFFF);
}

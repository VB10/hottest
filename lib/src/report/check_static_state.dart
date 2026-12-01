import 'dart:async';
import 'dart:io';
import 'package:hottest/src/project/paths.dart';
import 'package:hottest/src/project/sdk.dart';
import 'package:hottest/src/run/shared_set_ups.dart';
import 'package:hottest/src/static_state.dart';

const ignoreFile = 'test/static_state_ignore.txt';

List<String> ignoredStaticFields() {
  final file = File(ignoreFile);
  final lines = file.existsSync() ? file.readAsLinesSync() : const <String>[];
  return [
    // hottest's own worker, which declares other files than a fresh one.
    '$outDir/',
    ...lines.map((it) => it.trim()).where((it) => it.isNotEmpty && !it.startsWith('#')),
  ];
}

/// The name of [field] as the report and the ignore file show it.
///
/// Test files show relative to the project, so the ignore file is portable.
String nameOf(StaticField field) => field.qualifiedName.replaceFirst(Directory.current.uri.toString(), '');

bool isOwnField(StaticField field) {
  final uri = field.libraryUri;
  return uri.startsWith('package:${packageName()}/') || uri.startsWith('file:');
}

void printChanges(Iterable<StaticChange> changes) {
  for (final change in changes) {
    final finalNote = change.field.isFinal ? ', final' : '';
    stdout.writeln('  ${change.kind.name}$finalNote  ${nameOf(change.field)}: ${change.before} -> ${change.after}');
  }
}

void reportStaticState(List<StaticChange> changes, {required bool verbose}) {
  final ignored = ignoredStaticFields();
  final risks = changes.where((it) => it.isRisk && !ignored.any(nameOf(it.field).startsWith)).toList();
  final own = risks.where((it) => isOwnField(it.field)).toList();
  final changed = own.where((it) => it.kind != StaticChangeKind.initialized).toList();
  final shared = own.where((it) => it.kind == StaticChangeKind.initialized).toList();
  final dependencies = risks.where((it) => !isOwnField(it.field)).toList();
  if (risks.isEmpty) {
    stdout.writeln('Static state: the tests changed no static field they could share.');
    return;
  }
  if (changed.isNotEmpty) {
    stdout.writeln(
      '\n⚠ The tests changed ${changed.length} static field(s) of this project. '
      'A test that relies on one can pass alone but fail after others:',
    );
    printChanges(changed);
  }
  if (shared.isNotEmpty) {
    stdout.writeln(
      '\n${shared.length} static collection(s) of this project were created during the tests and are shared by '
      'every later test. They leak once a test changes them.',
    );
    if (verbose) {
      printChanges(shared);
    }
  }
  if (dependencies.isNotEmpty) {
    stdout.writeln('\n${dependencies.length} static field(s) of dependencies changed.');
    if (verbose) {
      printChanges(dependencies);
    }
  }
  if (!verbose && (shared.isNotEmpty || dependencies.isNotEmpty)) {
    stdout.writeln('--verbose lists them.');
  }
  stdout.writeln('Fields every test resets on purpose belong in $ignoreFile, one prefix per line.');
}

/// Lists what the tests of [testFiles] share through closure variables.
Future<void> reportSharedTestVariables(Sdk sdk, List<String> testFiles) async {
  final analysis = analysisFor(sdk);
  final (:found, :unread) = await analysis.sharedTestVariables(testFiles);
  final problem = analysis.problem;
  if (problem != null) {
    stderr.writeln('Skipped the shared test variable check, there is no analyzer to read the tests:\n$problem');
    return;
  }
  for (final MapEntry(key: path, value: why) in unread.entries) {
    stderr.writeln('Skipped the shared test variable check of $path: $why');
  }
  final findings = found;
  if (findings.isEmpty) {
    stdout.writeln('Shared test variables: none.');
    return;
  }
  stdout.writeln('\n⚠ ${findings.length} variable(s) are shared between the tests of a file:');
  for (final finding in findings) {
    stdout.writeln('  $finding');
  }
}

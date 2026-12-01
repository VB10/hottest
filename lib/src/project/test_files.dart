import 'dart:io';
import 'package:hottest/src/cli/options.dart';
import 'package:hottest/src/test_config.dart';
import 'package:hottest/src/test_on.dart';

/// The project's dart_test.yaml for the workers, see testConfigJson.
final Map<String, String>? testConfigEnvironment = () {
  final file = File('dart_test.yaml');
  if (!file.existsSync()) {
    return null;
  }
  final json = testConfigJson(file.readAsStringSync());
  return json == null ? null : {'HOTTEST_TEST_CONFIG': json};
}();

/// The test files to run, relative to the project.
List<String> selectTestFiles(Options options) {
  final files = <String>{};
  for (final path in options.paths.map(withForwardSlashes)) {
    final normalized = path.endsWith('/') ? path.substring(0, path.length - 1) : path;
    if (!normalized.startsWith('test/') && normalized != 'test') {
      throw UsageException('$path is not in test/');
    }
    if (File(normalized).existsSync()) {
      files.add(normalized);
      continue;
    }
    if (!Directory(normalized).existsSync()) {
      throw UsageException('$path does not exist');
    }
    files.addAll(
      Directory(normalized)
          .listSync(recursive: true)
          .whereType<File>()
          .map((f) => withForwardSlashes(f.path))
          .where((p) => p.endsWith('_test.dart')),
    );
  }
  return files
      .difference(options.excludes.map(withForwardSlashes).toSet())
      .where((file) => runsOnThisVm(File(file).readAsStringSync()))
      .toList()
    ..sort();
}

/// [path] with the slashes of a URI on Windows: the test files are named,
/// imported and reported by it, and a backslash in a Dart string escapes.
String withForwardSlashes(String path) => Platform.isWindows ? path.replaceAll(r'\', '/') : path;

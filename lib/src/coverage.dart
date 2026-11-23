/// Line coverage from the VM service, merged across workers and written as
/// lcov, like `flutter test --coverage`.
library;

import 'package:vm_service/vm_service.dart';

class LineCoverage {
  /// Hits per line per file. A line no worker ran has 0.
  final Map<String, Map<int, int>> _hits = {};

  /// Adds a coverage [report] of one isolate.
  ///
  /// [pathOf] maps a script URI to the path lcov names it by, or null to
  /// leave the script out.
  void add(SourceReport report, String? Function(String scriptUri) pathOf) {
    final scripts = report.scripts ?? const [];
    for (final range in report.ranges ?? const <SourceReportRange>[]) {
      final coverage = range.coverage;
      final scriptIndex = range.scriptIndex;
      if (coverage == null || scriptIndex == null) {
        continue;
      }
      final uri = scripts[scriptIndex].uri;
      final path = uri == null ? null : pathOf(uri);
      if (path == null) {
        continue;
      }
      final lines = _hits.putIfAbsent(path, () => {});
      for (final line in coverage.hits ?? const <int>[]) {
        lines[line] = (lines[line] ?? 0) + 1;
      }
      for (final line in coverage.misses ?? const <int>[]) {
        lines.putIfAbsent(line, () => 0);
      }
    }
  }

  String toLcov() {
    final buffer = StringBuffer();
    for (final path in _hits.keys.toList()..sort()) {
      final lines = _hits[path]!;
      final sorted = lines.keys.toList()..sort();
      buffer.writeln('SF:$path');
      for (final line in sorted) {
        buffer.writeln('DA:$line,${lines[line]}');
      }
      buffer
        ..writeln('LF:${lines.length}')
        ..writeln('LH:${lines.values.where((hits) => hits > 0).length}')
        ..writeln('end_of_record');
    }
    return buffer.toString();
  }
}

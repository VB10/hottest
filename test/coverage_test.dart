import 'package:robot_runner/src/coverage.dart';
import 'package:test/test.dart';
import 'package:vm_service/vm_service.dart';

SourceReport _report(String uri, {List<int> hits = const [], List<int> misses = const []}) {
  return SourceReport(
    ranges: [
      SourceReportRange(
        scriptIndex: 0,
        startPos: 0,
        endPos: 1,
        compiled: true,
        coverage: SourceReportCoverage(hits: hits, misses: misses),
      ),
    ],
    scripts: [ScriptRef(id: 'script', uri: uri)],
  );
}

void main() {
  test('a line is hit when any worker ran it', () {
    final coverage = LineCoverage()
      ..add(_report('package:app/a.dart', hits: [1], misses: [2, 3]), (uri) => 'lib/a.dart')
      ..add(_report('package:app/a.dart', hits: [1, 2], misses: [3]), (uri) => 'lib/a.dart');
    expect(coverage.toLcov(), 'SF:lib/a.dart\nDA:1,2\nDA:2,1\nDA:3,0\nLF:3\nLH:2\nend_of_record\n');
  });

  test('leaves out scripts without a path', () {
    final coverage = LineCoverage()..add(_report('package:flutter/a.dart', hits: [1]), (uri) => null);
    expect(coverage.toLcov(), isEmpty);
  });
}

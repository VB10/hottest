import 'dart:convert';

import 'package:shuttle/src/test_report.dart';
import 'package:test/test.dart';

final _report = TestReport([
  const TestRecord(
    file: 'test/a_test.dart',
    name: 'opens <settings> & "saves"',
    outcome: TestOutcome.passed,
    duration: Duration(milliseconds: 1200),
    url: 'file:///project/test/a_test.dart',
    line: 7,
    column: 3,
  ),
  const TestRecord(
    file: 'test/a_test.dart',
    name: 'fails',
    outcome: TestOutcome.failed,
    duration: Duration(milliseconds: 300),
    errors: ['Expected: 1\n  Actual: 2'],
    output: 'printed \u001b[31mred\u001b[0m',
  ),
  const TestRecord(file: 'test/b/b_test.dart', name: 'skipped', outcome: TestOutcome.skipped, duration: Duration.zero),
  const TestRecord(
    file: 'test/b/b_test.dart',
    name: 'flaky',
    outcome: TestOutcome.flaky,
    duration: Duration(milliseconds: 10),
    errors: ['Expected: 3'],
  ),
]);

void main() {
  group('json', () {
    final events = [
      for (final line in const LineSplitter().convert(_report.toJsonEvents())) jsonDecode(line) as Map<String, Object?>,
    ];

    test('follows the dart test protocol from start to done', () {
      expect(events.first['type'], 'start');
      expect(events.last, containsPair('type', 'done'));
      expect(events.last, containsPair('success', false));
      expect(events.where((e) => e['type'] == 'suite'), hasLength(2));
    });

    test('a test has its location and result', () {
      final start = events.firstWhere((e) => e['type'] == 'testStart');
      final test = start['test']! as Map;
      expect(test, containsPair('line', 7));
      expect(test, containsPair('url', 'file:///project/test/a_test.dart'));
      final done = events.firstWhere((e) => e['type'] == 'testDone' && e['testID'] == test['id']);
      expect(done, containsPair('result', 'success'));
      expect(done['time'], 1200);
    });

    test('a failure reports its errors and output before it is done', () {
      final start = events.firstWhere((e) => e['type'] == 'testStart' && (e['test']! as Map)['name'] == 'fails');
      final id = (start['test']! as Map)['id'];
      final types = events.where((e) => e['testID'] == id).map((e) => e['type']);
      expect(types, ['print', 'error', 'testDone']);
    });

    test('a flaky test fails with a flaky error', () {
      final done = events.lastWhere((e) => e['type'] == 'testDone');
      expect(done, containsPair('result', 'failure'));
      final errors = events.where((e) => e['type'] == 'error' && e['testID'] == done['testID']);
      expect(errors.first['error'], startsWith('flaky:'));
    });

    test('a skipped test is done with skipped', () {
      final done = events.lastWhere((e) => e['type'] == 'testDone' && e['skipped'] == true);
      expect(done, containsPair('skipped', true));
      expect(done, containsPair('result', 'success'));
    });
  });

  group('junit', () {
    final xml = _report.toJUnitXml();

    test('counts per run and per file', () {
      expect(xml, contains('<testsuites tests="4" failures="2" skipped="1" time="1.510">'));
      expect(xml, contains('<testsuite name="test/a_test.dart" tests="2" failures="1" skipped="0" time="1.500">'));
      expect(xml, contains('classname="test.b.b_test"'));
    });

    test('escapes names and drops control characters', () {
      expect(xml, contains('name="opens &lt;settings&gt; &amp; &quot;saves&quot;"'));
      expect(xml, contains('<system-out>printed [31mred[0m</system-out>'));
    });

    test('a failure has the first error line as message', () {
      expect(xml, contains('<failure message="Expected: 1">Expected: 1\n  Actual: 2</failure>'));
    });

    test('a skipped test is marked', () {
      expect(xml, contains('<skipped/>'));
    });

    test('a flaky test is a failure that says so', () {
      expect(xml, contains('<failure message="flaky: failed after other tests'));
    });
  });
}

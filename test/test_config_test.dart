import 'dart:convert';

import 'package:hottest/src/test_config.dart';
import 'package:test/test.dart';

void main() {
  group('testConfigJson', () {
    test('keeps timeouts, platforms and tag rules', () {
      final json = testConfigJson('''
timeout: 3m
test_on: vm
reporter: failures-only
tags:
  presubmit-only:
    skip: "Should only be run during presubmit"
  large_test:
    timeout: 2x
  flaky:
''');
      expect(jsonDecode(json!), {
        'timeout': '3m',
        'test_on': 'vm',
        'tags': {
          'presubmit-only': {'skip': 'Should only be run during presubmit'},
          'large_test': {'timeout': '2x'},
          'flaky': <String, Object?>{},
        },
      });
    });

    test('ignores an empty file', () {
      expect(testConfigJson(''), isNull);
    });
  });

  group('fileAnnotationArguments', () {
    test('copies literal annotations', () {
      const source = '''
@Timeout.factor(2)
@TestOn('vm')
@Tags(['presubmit-only'])
@Skip('broken on CI')
library;

import 'package:test/test.dart';
''';
      expect(
        fileAnnotationArguments(source),
        ", timeout: Timeout.factor(2), tags: Tags(['presubmit-only']).tags.toList(), skip: Skip('broken on CI').reason ?? true",
      );
    });

    test('copies durations and Timeout.none', () {
      expect(
        fileAnnotationArguments('@Timeout(Duration(minutes: 2))\nlibrary;\n'),
        ', timeout: Timeout(Duration(minutes: 2))',
      );
      expect(fileAnnotationArguments('@Timeout.none\nlibrary;\n'), ', timeout: Timeout.none');
    });

    test('leaves out annotations that name constants', () {
      expect(fileAnnotationArguments('@Timeout(kLongTimeout)\nlibrary;\n'), '');
    });

    test('only reads the library annotations', () {
      expect(fileAnnotationArguments("import 'a.dart';\n\n@Timeout.factor(2)\nvoid helper() {}\n"), '');
    });
  });
}

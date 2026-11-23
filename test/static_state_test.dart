import 'package:robot_runner/src/static_state.dart';
import 'package:test/test.dart';

const _field = StaticField(libraryUri: 'package:app/a.dart', className: 'Cache', name: 'entries', isFinal: true);
const _other = StaticField(libraryUri: 'package:app/b.dart', name: 'counter', isFinal: false);

StaticChange _onlyChange(StaticValue before, StaticValue after) {
  final changes = StaticStateSnapshot({_field: after}).diff(StaticStateSnapshot({_field: before}));
  expect(changes, hasLength(1));
  return changes.single;
}

void main() {
  group('diff', () {
    test('an equal value is no change', () {
      const value = ObjectValue(type: 'Foo', identityHashCode: 1);
      expect(StaticStateSnapshot({_field: value}).diff(StaticStateSnapshot({_field: value})), isEmpty);
    });

    test('a lazy static that got a value is initialized', () {
      final change = _onlyChange(const UninitializedValue(), const ObjectValue(type: 'Foo', identityHashCode: 1));
      expect(change.kind, StaticChangeKind.initialized);
    });

    test('another object is reassigned', () {
      final change = _onlyChange(
        const ObjectValue(type: 'Foo', identityHashCode: 1),
        const ObjectValue(type: 'Foo', identityHashCode: 2),
      );
      expect(change.kind, StaticChangeKind.reassigned);
    });

    test('a changed primitive is reassigned', () {
      final change = _onlyChange(const PrimitiveValue('int', '1'), const PrimitiveValue('int', '2'));
      expect(change.kind, StaticChangeKind.reassigned);
    });

    test('the same collection with another length is mutated', () {
      final change = _onlyChange(
        const ObjectValue(type: '_Map', identityHashCode: 1, length: 0),
        const ObjectValue(type: '_Map', identityHashCode: 1, length: 3),
      );
      expect(change.kind, StaticChangeKind.mutated);
    });

    test('a field only one snapshot has is skipped', () {
      final after = StaticStateSnapshot({
        _field: const PrimitiveValue('int', '1'),
        _other: const PrimitiveValue('int', '1'),
      });
      expect(after.diff(StaticStateSnapshot({_field: const PrimitiveValue('int', '1')})), isEmpty);
    });

    test('changes are sorted by field', () {
      final before = StaticStateSnapshot({
        _other: const PrimitiveValue('int', '1'),
        _field: const UninitializedValue(),
      });
      final after = StaticStateSnapshot({
        _other: const PrimitiveValue('int', '2'),
        _field: const ObjectValue(type: 'Foo', identityHashCode: 1),
      });
      expect(after.diff(before).map((it) => it.field), [_field, _other]);
    });
  });

  group('diff across isolates', () {
    List<StaticChange> across(StaticValue fresh, StaticValue shared) {
      return StaticStateSnapshot({_field: shared}).diff(StaticStateSnapshot({_field: fresh}), sameIsolate: false);
    }

    test('the same kind of object is no difference', () {
      expect(
        across(
          const ObjectValue(type: 'Foo', identityHashCode: 1),
          const ObjectValue(type: 'Foo', identityHashCode: 2),
        ),
        isEmpty,
      );
    });

    test('a collection with another length is mutated', () {
      final changes = across(
        const ObjectValue(type: '_List', identityHashCode: 1, length: 0),
        const ObjectValue(type: '_List', identityHashCode: 2, length: 4),
      );
      expect(changes.single.kind, StaticChangeKind.mutated);
    });

    test('an object of another type is reassigned', () {
      final changes = across(
        const ObjectValue(type: 'Foo', identityHashCode: 1),
        const ObjectValue(type: 'Bar', identityHashCode: 1),
      );
      expect(changes.single.kind, StaticChangeKind.reassigned);
    });
  });

  group('isRisk', () {
    test('an initialized constant object is no risk', () {
      expect(
        _onlyChange(const UninitializedValue(), const ObjectValue(type: 'Guid', identityHashCode: 1)).isRisk,
        isFalse,
      );
    });

    test('an initialized collection is shared by later tests', () {
      final change = _onlyChange(
        const UninitializedValue(),
        const ObjectValue(type: '_List', identityHashCode: 1, length: 2),
      );
      expect(change.isRisk, isTrue);
    });

    test('a reassigned or mutated field is a risk', () {
      expect(_onlyChange(const PrimitiveValue('bool', 'false'), const PrimitiveValue('bool', 'true')).isRisk, isTrue);
      final mutated = _onlyChange(
        const ObjectValue(type: '_List', identityHashCode: 1, length: 0),
        const ObjectValue(type: '_List', identityHashCode: 1, length: 1),
      );
      expect(mutated.isRisk, isTrue);
    });
  });

  group('LibraryScope.project', () {
    final scope = LibraryScope.project();

    test('reads the project and its dependencies', () {
      expect(scope.contains('package:app/a.dart'), isTrue);
      expect(scope.contains('package:intl/intl.dart'), isTrue);
      expect(scope.contains('file:///project/test/a_test.dart'), isTrue);
    });

    test('skips the SDK and test tooling', () {
      expect(scope.contains('dart:core'), isFalse);
      expect(scope.contains('package:flutter/widgets.dart'), isFalse);
      expect(scope.contains('package:flutter_test/flutter_test.dart'), isFalse);
      expect(scope.contains('package:spot/spot.dart'), isFalse);
    });
  });

  test('qualifiedName names library, class and field', () {
    expect(_field.qualifiedName, 'package:app/a.dart Cache.entries');
    expect(_other.qualifiedName, 'package:app/b.dart counter');
  });
}

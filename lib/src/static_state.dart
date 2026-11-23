/// Finds static state that tests share through a long-lived isolate.
///
/// Test runners that reuse an isolate across tests are fast, but a static
/// field one test changes is still changed in the next. Such a test passes
/// alone and fails after others, or the other way round.
///
/// [StaticFieldIndex.build] finds every static and top-level field of the
/// libraries in scope, and [StaticStateSnapshot.read] reads their values
/// through the VM service. [StaticStateSnapshot.diff] compares two snapshots
/// of the same isolate and classifies each change as a [StaticChangeKind].
///
/// The comparison is shallow: it sees a field point to another object, a
/// primitive change, or a collection change its length. A change deep inside
/// an object graph is invisible.
library;

import 'dart:async';

import 'package:vm_service/vm_service.dart' as vm;

/// The values of all static fields in a [LibraryScope] at one moment.
class StaticStateSnapshot {
  StaticStateSnapshot(this.values);

  final Map<StaticField, StaticValue> values;

  /// Reads the fields of [index] in [isolateId].
  ///
  /// Reads run [concurrency] at a time, because serving them in parallel
  /// overlaps the VM service round trips.
  static Future<StaticStateSnapshot> read(
    vm.VmService service,
    String isolateId,
    StaticFieldIndex index, {
    int concurrency = 32,
  }) async {
    final values = <StaticField, StaticValue>{};
    await _forEachLimited(index.fields.entries.toList(), concurrency, (entry) async {
      final object = await service.getObject(isolateId, entry.value) as vm.Field;
      values[entry.key] = _valueOf(object.staticValue);
    });
    return StaticStateSnapshot(values);
  }

  /// Changes from [before] to this snapshot, sorted by field.
  ///
  /// Fields only one of the snapshots has, for example from a library loaded
  /// in between, are skipped.
  ///
  /// [before] may come from another isolate running the same program, for
  /// example one that ran fewer tests, when [sameIsolate] is false.
  /// Identity hash codes differ between isolates, so objects then compare by
  /// type and length only.
  List<StaticChange> diff(StaticStateSnapshot before, {bool sameIsolate = true}) {
    StaticChange? change(MapEntry<StaticField, StaticValue> entry) {
      final previous = before.values[entry.key];
      if (previous == null) {
        return null;
      }
      return _change(
        entry.key,
        sameIsolate ? previous : previous._shape,
        sameIsolate ? entry.value : entry.value._shape,
      );
    }

    return values.entries.map(change).nonNulls.toList()
      ..sort((a, b) => a.field.qualifiedName.compareTo(b.field.qualifiedName));
  }
}

/// Where the static fields of a program are, for [StaticStateSnapshot.read].
///
/// Building it walks every library and class, which costs most of a snapshot.
/// Field ids depend only on the program, so one index serves every isolate
/// running the same kernel.
class StaticFieldIndex {
  StaticFieldIndex(this.fields);

  /// VM service object id of each field.
  final Map<StaticField, String> fields;

  /// Indexes all non-const static and top-level fields in [scope].
  static Future<StaticFieldIndex> build(
    vm.VmService service,
    String isolateId, {
    required LibraryScope scope,
    int concurrency = 32,
  }) async {
    final isolate = await service.getIsolate(isolateId);
    final libraries = [
      for (final library in isolate.libraries ?? <vm.LibraryRef>[])
        if (scope.contains(library.uri ?? '')) library,
    ];
    final fields = <StaticField, String>{};
    await _forEachLimited(libraries, concurrency, (libraryRef) async {
      final library = await service.getObject(isolateId, libraryRef.id!) as vm.Library;
      for (final variable in library.variables ?? <vm.FieldRef>[]) {
        if (!(variable.isConst ?? false)) {
          fields[_field(library.uri!, null, variable)] = variable.id!;
        }
      }
      for (final classRef in library.classes ?? <vm.ClassRef>[]) {
        final cls = await service.getObject(isolateId, classRef.id!) as vm.Class;
        for (final field in cls.fields ?? <vm.FieldRef>[]) {
          final isMutableStatic = (field.isStatic ?? false) && !(field.isConst ?? false);
          if (isMutableStatic) {
            fields[_field(library.uri!, classRef.name, field)] = field.id!;
          }
        }
      }
    });
    return StaticFieldIndex(fields);
  }
}

/// A static or top-level field.
class StaticField {
  const StaticField({required this.libraryUri, required this.name, this.className, required this.isFinal});

  final String libraryUri;

  /// The declaring class, or null for a top-level field.
  final String? className;

  final String name;

  /// A final field can't be reassigned, only its object can change.
  final bool isFinal;

  /// `package:app/a.dart Foo.bar` or `package:app/a.dart bar`.
  String get qualifiedName => className == null ? '$libraryUri $name' : '$libraryUri $className.$name';

  @override
  bool operator ==(Object other) => other is StaticField && other.qualifiedName == qualifiedName;

  @override
  int get hashCode => qualifiedName.hashCode;

  @override
  String toString() => qualifiedName;
}

/// What a [StaticField] held when the snapshot was taken.
sealed class StaticValue {
  const StaticValue();

  /// This value without what only identifies it within one isolate.
  StaticValue get _shape {
    return switch (this) {
      final ObjectValue value => ObjectValue(type: value.type, identityHashCode: 0, length: value.length),
      _ => this,
    };
  }
}

/// A lazily initialized static that nothing has read yet.
class UninitializedValue extends StaticValue {
  const UninitializedValue();

  @override
  String toString() => 'uninitialized';
}

/// A primitive the VM shows by value: null, bool, int, double or String.
class PrimitiveValue extends StaticValue {
  const PrimitiveValue(this.type, this.value);

  final String type;
  final String value;

  @override
  bool operator ==(Object other) => other is PrimitiveValue && other.type == type && other.value == value;

  @override
  int get hashCode => Object.hash(type, value);

  @override
  String toString() => '$type $value';
}

/// Any other object, identified by its identity hash code.
class ObjectValue extends StaticValue {
  const ObjectValue({required this.type, required this.identityHashCode, this.length});

  final String type;
  final int identityHashCode;

  /// Element count of a list, map, set or typed data list, null for any
  /// other object.
  final int? length;

  bool get isCollection => length != null;

  @override
  bool operator ==(Object other) {
    return other is ObjectValue &&
        other.type == type &&
        other.identityHashCode == identityHashCode &&
        other.length == length;
  }

  @override
  int get hashCode => Object.hash(type, identityHashCode, length);

  @override
  String toString() => length == null ? '$type#$identityHashCode' : '$type#$identityHashCode(length: $length)';
}

enum StaticChangeKind {
  /// A lazy static got its first value.
  ///
  /// Harmless for constants. A collection initialized this way is shared by
  /// every later test, which leaks once a test changes it.
  initialized,

  /// The field holds another value. Restorable by assignment unless final.
  reassigned,

  /// The same collection with another length. An assignment can't undo it.
  mutated,
}

class StaticChange {
  const StaticChange({required this.field, required this.kind, required this.before, required this.after});

  final StaticField field;
  final StaticChangeKind kind;
  final StaticValue before;
  final StaticValue after;

  /// Whether this change can make a test depend on the tests before it.
  ///
  /// A lazy static that got a value is only a risk when that value is a
  /// collection other tests can change. Everything else that changed is.
  bool get isRisk {
    return switch (kind) {
      StaticChangeKind.initialized => after is ObjectValue && (after as ObjectValue).isCollection,
      StaticChangeKind.reassigned || StaticChangeKind.mutated => true,
    };
  }

  @override
  String toString() => '$field: $before -> $after';
}

/// Which libraries a snapshot reads.
class LibraryScope {
  const LibraryScope({required this.include, this.exclude = const []});

  /// The project's own libraries and its dependencies, without the Flutter
  /// SDK and the test tooling, whose statics every test resets anyway.
  factory LibraryScope.project() => const LibraryScope(include: [''], exclude: defaultExcludes);

  /// URI prefixes of libraries that are tooling, not tested code.
  static const List<String> defaultExcludes = [
    'dart:',
    'package:flutter/',
    'package:flutter_test/',
    'package:test_api/',
    'package:matcher/',
    'package:stack_trace/',
    'package:spot/',
    'package:checks/',
    'package:leak_tracker',
    'package:fake_async/',
    'package:vm_service/',
  ];

  /// URI prefixes to read. An empty prefix matches every library.
  final List<String> include;

  final List<String> exclude;

  bool contains(String uri) {
    if (exclude.any(uri.startsWith)) {
      return false;
    }
    return include.any(uri.startsWith);
  }
}

StaticChange? _change(StaticField field, StaticValue before, StaticValue after) {
  if (before == after) {
    return null;
  }
  return StaticChange(field: field, kind: _classify(before, after), before: before, after: after);
}

StaticChangeKind _classify(StaticValue before, StaticValue after) {
  if (before is UninitializedValue) {
    return StaticChangeKind.initialized;
  }
  final sameObject =
      before is ObjectValue &&
      after is ObjectValue &&
      before.type == after.type &&
      before.identityHashCode == after.identityHashCode;
  if (sameObject) {
    return StaticChangeKind.mutated;
  }
  return StaticChangeKind.reassigned;
}

StaticField _field(String libraryUri, String? className, vm.FieldRef ref) {
  return StaticField(libraryUri: libraryUri, className: className, name: ref.name!, isFinal: ref.isFinal ?? false);
}

StaticValue _valueOf(Object? value) {
  if (value is! vm.InstanceRef) {
    // A Sentinel: the field was never read, or is being initialized.
    return const UninitializedValue();
  }
  final type = value.classRef?.name ?? value.kind ?? '?';
  final primitive = value.valueAsString;
  if (primitive != null) {
    return PrimitiveValue(type, primitive);
  }
  // The VM reports a length for plain instances too, so ask the kind.
  final isCollection = _collectionKinds.contains(value.kind) || (value.kind ?? '').endsWith('List');
  return ObjectValue(
    type: type,
    identityHashCode: value.identityHashCode ?? 0,
    length: isCollection ? value.length : null,
  );
}

const Set<String> _collectionKinds = {vm.InstanceKind.kList, vm.InstanceKind.kMap, vm.InstanceKind.kSet};

Future<void> _forEachLimited<T>(List<T> items, int concurrency, Future<void> Function(T item) action) async {
  var next = 0;
  Future<void> lane() async {
    while (next < items.length) {
      await action(items[next++]);
    }
  }

  await Future.wait([for (var i = 0; i < concurrency; i++) lane()]);
}

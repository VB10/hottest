import 'package:hottest/src/package_kernels.dart';
import 'package:test/test.dart';

void main() {
  Map<String, String> keys(Map<String, PackageNode> packages, {String config = 'sdk'}) {
    return packageKernelKeys(config, packages);
  }

  final base = {
    'app': PackageNode(version: '1.0.0', dependencies: ['a']),
    'a': PackageNode(version: '1.0.0', dependencies: ['b']),
    'b': PackageNode(version: '1.0.0', dependencies: []),
    'other': PackageNode(version: '1.0.0', dependencies: []),
  };

  test('a package keeps its key in another project with the same dependencies', () {
    final elsewhere = {
      'tool': PackageNode(version: '3.0.0', dependencies: ['a']),
      'a': PackageNode(version: '1.0.0', dependencies: ['b']),
      'b': PackageNode(version: '1.0.0', dependencies: []),
    };
    expect(keys(elsewhere)['a'], keys(base)['a']);
  });

  test('a new version of a dependency changes the key of everything above it', () {
    final updated = {...base, 'b': PackageNode(version: '1.1.0', dependencies: [])};
    expect(keys(updated)['b'], isNot(keys(base)['b']));
    expect(keys(updated)['a'], isNot(keys(base)['a']));
    expect(keys(updated)['app'], isNot(keys(base)['app']));
    expect(keys(updated)['other'], keys(base)['other']);
  });

  test('changed files of an unpinned package change its key', () {
    final edited = {...base, 'b': PackageNode(version: '1.0.0', dependencies: [], files: 'changed')};
    expect(keys(edited)['b'], isNot(keys(base)['b']));
    expect(keys(edited)['a'], isNot(keys(base)['a']));
  });

  test('other compile options change every key', () {
    final withDefine = keys(base, config: 'sdk -DX=1');
    for (final name in base.keys) {
      expect(withDefine[name], isNot(keys(base)[name]));
    }
  });

  test('a dependency cycle ends', () {
    final cycle = {
      'a': PackageNode(version: '1.0.0', dependencies: ['b']),
      'b': PackageNode(version: '1.0.0', dependencies: ['a']),
    };
    expect(keys(cycle).keys, unorderedEquals(['a', 'b']));
  });

  test('orders every package after its dependencies', () {
    final order = dependencyOrder({
      'flutter': PackageNode(version: '0.0.0', dependencies: ['collection', 'meta']),
      'app': PackageNode(version: '1.0.0', dependencies: ['flutter', 'clock']),
      'clock': PackageNode(version: '1.0.0', dependencies: []),
      'collection': PackageNode(version: '1.0.0', dependencies: ['meta']),
      'meta': PackageNode(version: '1.0.0', dependencies: []),
    });
    expect(order, hasLength(5));
    for (final (package, dependency) in [
      ('flutter', 'collection'),
      ('flutter', 'meta'),
      ('collection', 'meta'),
      ('app', 'flutter'),
      ('app', 'clock'),
    ]) {
      expect(order.indexOf(dependency), lessThan(order.indexOf(package)), reason: '$dependency before $package');
    }
  });

  test('reads dependencies and dev dependencies from the package graph', () {
    final graph = packageGraph({
      'roots': ['app'],
      'packages': [
        {
          'name': 'app',
          'version': '1.0.0',
          'dependencies': ['a'],
          'devDependencies': ['test'],
        },
        {'name': 'a', 'version': '2.0.0', 'dependencies': <String>[]},
      ],
    });
    expect(graph['app']!.dependencies, ['a', 'test']);
    expect(graph['a']!.version, '2.0.0');
  });

  test('a workspace member reaches only the packages of its own graph', () {
    final graph = {
      'packages': [
        {
          'name': 'dart_pkg',
          'dependencies': ['meta'],
          'devDependencies': ['test'],
        },
        {
          'name': 'flutter_pkg',
          'dependencies': ['flutter'],
          'devDependencies': ['flutter_test'],
        },
        {
          'name': 'test',
          'dependencies': ['meta'],
        },
        {
          'name': 'meta',
          'dependencies': <String>[],
          // Not the root's: a dependency's dev dependencies are not followed.
          'devDependencies': ['flutter_test'],
        },
      ],
    };
    expect(reaches(graph, 'dart_pkg', 'flutter_test'), isFalse);
    expect(reaches(graph, 'flutter_pkg', 'flutter_test'), isTrue);
    expect(reaches(graph, 'dart_pkg', 'meta'), isTrue);
  });
}

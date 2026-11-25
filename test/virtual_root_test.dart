import 'package:shuttle/src/virtual_root.dart';
import 'package:test/test.dart';

void main() {
  group('the root of', () {
    test('a project alone is the project', () {
      final root = VirtualRoot.of(
        current: '/work/app',
        packageConfig: '.dart_tool/package_config.json',
        packageRootUris: ['../', 'file:///home/.pub-cache/hosted/pub.dev/clock-1.1.3'],
      );
      expect(_posix(root.path), '/work/app');
    });

    test('a project with a path dependency next to it holds both', () {
      final root = VirtualRoot.of(
        current: '/work/repo/app',
        packageConfig: '.dart_tool/package_config.json',
        packageRootUris: ['../', '../../ui', '../../packages/api/'],
      );
      expect(_posix(root.path), '/work/repo');
    });

    test('a package of a workspace is the workspace', () {
      final root = VirtualRoot.of(
        current: '/work/repo/packages/app',
        packageConfig: '/work/repo/.dart_tool/package_config.json',
        packageRootUris: ['../packages/app', '../packages/core'],
      );
      expect(_posix(root.path), '/work/repo');
    });

    test('an absolute path dependency does not raise it', () {
      final root = VirtualRoot.of(
        current: '/work/app',
        packageConfig: '.dart_tool/package_config.json',
        packageRootUris: ['../', '/elsewhere/spot'],
      );
      expect(_posix(root.path), '/work/app');
    });
  });

  final root = VirtualRoot('/work/my repo');

  test('names a file by its place below the root', () {
    expect(root.uriOf('build/entry.dart', current: '/work/my repo/app'), 'org-dartlang-root:///app/build/entry.dart');
    expect(root.uriOf('/work/my repo/a.dart', current: '/work/my repo/app'), 'org-dartlang-root:///a.dart');
  });

  test('finds the file of a URI of the root, and only of the root', () {
    expect(root.fileOf(Uri.parse('org-dartlang-root:///app/test/a_test.dart')), '/work/my repo/app/test/a_test.dart');
    expect(root.fileOf(Uri.parse(root.uriOf('a b.dart', current: '/work/my repo'))), '/work/my repo/a b.dart');
    expect(root.fileOf(Uri.parse('file:///work/a.dart')), isNull);
  });

  test('says where the project is below the root', () {
    expect(root.relative('/work/my repo'), '');
    expect(root.relative('/work/my repo/app'), 'app');
  });

  test('puts real paths into what the compiler and the workers print', () {
    expect(
      root.inPaths('org-dartlang-root:///test/a_test.dart:3:5: Error: x'),
      '/work/my repo/test/a_test.dart:3:5: Error: x',
    );
    expect(
      root.inFileUris('#4 main (org-dartlang-root:///test/a_test.dart:8:5)'),
      '#4 main (file:///work/my%20repo/test/a_test.dart:8:5)',
    );
  });
}

/// The roots are found with the separators of the host, the paths above are
/// written with slashes.
String _posix(String path) => path.replaceAll(r'\', '/');

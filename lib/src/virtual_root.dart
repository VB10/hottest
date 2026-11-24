/// The directory the compiler knows the project's files relative to, so a
/// kernel does not hold the path of the checkout it was compiled in.
///
/// The frontend server names a file below [path] `org-dartlang-root:///…`
/// instead of `file:///…`. Another checkout of the project then starts its
/// compile from the same kernel and compiles only what differs, instead of
/// everything. Whatever a compile or a worker prints is mapped back to real
/// paths with [inPaths] and [inFileUris].
class VirtualRoot {
  VirtualRoot(String path) : path = _withoutSlash(path);

  /// The lowest directory that holds the project in [current], its package
  /// config and every package the config refers to by a relative path, like
  /// a path dependency next to the project.
  ///
  /// Packages with an absolute path, like the pub cache and the SDK, are the
  /// same from every checkout and stay as they are.
  factory VirtualRoot.of({
    required String current,
    required String packageConfig,
    required Iterable<String> packageRootUris,
  }) {
    final configUri = Uri.file(_absolute(packageConfig, current));
    final inside = [
      Uri.directory(current),
      configUri.resolve('..'),
      for (final rootUri in packageRootUris)
        if (_isRelative(rootUri)) configUri.resolve(_withSlash(rootUri)),
    ];
    var common = inside.first.pathSegments.where((it) => it.isNotEmpty).toList();
    for (final uri in inside.skip(1)) {
      final segments = uri.pathSegments.where((it) => it.isNotEmpty).toList();
      var shared = 0;
      while (shared < common.length && shared < segments.length && common[shared] == segments[shared]) {
        shared++;
      }
      common = common.sublist(0, shared);
    }
    return VirtualRoot(Uri(scheme: 'file', pathSegments: ['', ...common]).toFilePath());
  }

  static const scheme = 'org-dartlang-root';
  static const _prefix = '$scheme:///';

  /// Absolute, without a trailing slash.
  final String path;

  /// The URI the compiler knows [file] by, which is a path below [path],
  /// absolute or relative to [current].
  String uriOf(String file, {required String current}) {
    final absolute = _absolute(file, current);
    assert(absolute.startsWith('$path/'), '$absolute is not below $path');
    return '$_prefix${Uri.file(absolute.substring(path.length + 1)).path}';
  }

  /// [current] relative to [path], which is the same in every checkout as
  /// long as the root is the top of the project.
  String relative(String current) => current == path ? '' : current.substring(path.length + 1);

  /// The file of [uri], null when it is not below this root.
  String? fileOf(Uri uri) => uri.scheme == scheme ? '$path${Uri.decodeComponent(uri.path)}' : null;

  /// [text] with paths for the root's URIs, as the compiler prints files.
  String inPaths(String text) => text.replaceAll(_prefix, '$path/');

  /// [text] with file URIs for the root's URIs, as stack traces have them.
  String inFileUris(String text) => text.replaceAll(_prefix, '${Uri.directory(path)}');
}

/// Whether a package config refers to a package relative to itself.
bool _isRelative(String rootUri) => !Uri.parse(rootUri).hasScheme && !rootUri.startsWith('/');

String _absolute(String file, String current) => file.startsWith('/') ? file : '$current/$file';

String _withSlash(String path) => path.endsWith('/') ? path : '$path/';

String _withoutSlash(String path) => path.length > 1 && path.endsWith('/') ? path.substring(0, path.length - 1) : path;

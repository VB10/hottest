import 'dart:io';
import 'package:hottest/src/cli/cache.dart';
import 'package:hottest/src/cli/options.dart';
import 'package:hottest/src/compile/frontend_server.dart';
import 'package:hottest/src/compile/package_kernel_cache.dart';
import 'package:hottest/src/package_kernels.dart';
import 'package:hottest/src/project/paths.dart';
import 'package:hottest/src/project/sdk.dart';

/// Kernel of an earlier compile of the project with the same dependencies, in
/// `~/.cache/hottest/kernel`, for a build directory without one: on CI, in a
/// worktree, in a fresh clone.
///
/// The frontend server starts from it and compiles the sources whose content
/// changed, usually a few of the project's. The kernel names the files by
/// their paths, as `flutter test` does: a test that reads its own file from a
/// stack frame or `Platform.script` finds it. So each checkout has its own.
/// After a change of the dependencies the compile starts from the package
/// kernels instead, see [PackageKernels]. Caching `~/.cache/hottest` on CI,
/// next to the pub cache, keeps both there.
class KernelCache {
  KernelCache(Sdk sdk, Options options) : _file = File(kernelCachePath(sdk, options));

  final File _file;

  /// Copies the cached kernel to [dill], false when there is none.
  bool restore(File dill) {
    if (!_file.existsSync()) {
      return false;
    }
    try {
      dill.parent.createSync(recursive: true);
      _file.copySync(dill.path);
      return true;
    } on FileSystemException {
      return false;
    }
  }

  /// What the tests took last time, so a build directory without them still
  /// runs the longest first and splits the workers by time.
  static const _timingFiles = ['timings.json', 'set_up.json'];

  void restoreTimings() {
    for (final name in _timingFiles) {
      final cached = File('${_file.path}.$name');
      final own = File('$outDir/$name');
      if (own.existsSync() || !cached.existsSync()) {
        continue;
      }
      try {
        own.parent.createSync(recursive: true);
        cached.copySync(own.path);
      } on FileSystemException {
        // Without them the tests run in declaration order.
      }
    }
  }

  /// Whether [store] added a kernel, which [storeTimings] trims the cache
  /// for, after the tests instead of before.
  var _stored = false;

  void storeTimings() {
    if (_stored) {
      try {
        // A new project kernel takes from what the package kernels may use.
        trimPackageKernels();
      } on FileSystemException {
        // Another run trims the same files, the next one keeps to the limit.
      }
    }
    for (final name in _timingFiles) {
      final own = File('$outDir/$name');
      if (!own.existsSync()) {
        continue;
      }
      try {
        final temporary = File('${_file.path}.$name.$pid');
        temporary.parent.createSync(recursive: true);
        own.copySync(temporary.path);
        temporary.renameSync('${_file.path}.$name');
      } on FileSystemException {
        // The next cold run orders the tests by declaration instead.
      }
    }
  }

  /// Keeps [dill] for the next build directory without one.
  void store(File dill) {
    try {
      _file.parent.createSync(recursive: true);
      // Another run may read the cache meanwhile, so it only ever sees a
      // complete file.
      final temporary = File('${_file.path}.$pid');
      dill.copySync(temporary.path);
      temporary.renameSync(_file.path);
      keepNewestKernels(_file.parent, 4);
      _stored = true;
    } on FileSystemException catch (error) {
      stderr.writeln('Could not cache the compiled tests in ${_file.parent.path}: ${error.message}');
    }
  }
}

/// Deletes all but the [count] newest kernels in [directory], each takes a
/// few hundred megabytes, with the timings that belong to them.
void keepNewestKernels(Directory directory, int count) {
  final kernels = directory.listSync().whereType<File>().where((it) => it.path.endsWith('.dill')).toList()
    ..sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
  for (final old in kernels.skip(count)) {
    for (final file in directory.listSync().whereType<File>()) {
      if (file.path.startsWith(old.path)) {
        file.deleteSync();
      }
    }
  }
}

/// One kernel per SDK, compile options and lockfile.

String kernelCachePath(Sdk sdk, Options options) {
  final lockfile = File(lockfilePath);
  final key = stableHash([
    // The kernel names the project's files by their paths.
    Directory.current.path,
    sdk.frontendServer,
    // The defines among them change constants, which a compile from the
    // kernel keeps.
    ...compileFlags(sdk, options),
    if (lockfile.existsSync()) lockfile.readAsStringSync(),
  ]);
  return '$cacheRoot/kernel/$key.dill';
}

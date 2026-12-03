import 'dart:io';

import 'package:hottest/src/project/paths.dart';

/// The size the cache keeps to, unless `hottest cache max-size` set another.
const defaultMaxCacheBytes = 5 << 30;

/// The setting of `hottest cache max-size`, kept in the cache it limits.
File get _maxSizeFile => File('$cacheRoot/max_size');

const _cacheUsage = '''
Usage: hottest cache                    Show where the cache is and its size.
       hottest cache clean              Delete the cache.
       hottest cache max-size [size]    Show or set the size it keeps to,
                                        like 2GB or 500MB.
''';

/// `hottest cache [clean | max-size [size]]`.
int cacheCommand(List<String> args) {
  try {
    return _cacheCommand(args);
  } on FileSystemException catch (error) {
    // An unreadable cache, which hottest could not have written either.
    final reason = error.osError == null ? '' : ', ${error.osError!.message}';
    stderr.writeln('${error.message}: ${error.path}$reason');
    return 1;
  }
}

int _cacheCommand(List<String> args) {
  switch (args) {
    case []:
      final root = Directory(cacheRoot);
      stdout.writeln('${root.path}, at most ${formatSize(maxCacheBytes)}');
      if (!root.existsSync()) {
        stdout.writeln('  empty');
        return 0;
      }
      var total = 0;
      for (final entry in _ownEntries(root)..sort((a, b) => a.path.compareTo(b.path))) {
        final bytes = entry is Directory ? bytesIn(entry) : 0;
        total += bytes;
        stdout.writeln('  ${formatSize(bytes).padLeft(9)}  ${_nameOf(entry)}');
      }
      stdout.writeln('  ${formatSize(total).padLeft(9)}  in all');
      return 0;
    case ['clean']:
      final root = Directory(cacheRoot);
      stdout.writeln('Deleted ${formatSize(cleanCache(root))} in ${root.path}');
      return 0;
    case ['max-size']:
      stdout.writeln(formatSize(maxCacheBytes));
      return 0;
    case ['max-size', final size]:
      final bytes = parseSize(size);
      if (bytes == null) {
        stderr.writeln('$size is no size, give it like 2GB or 500MB.');
        return 64;
      }
      _maxSizeFile.parent.createSync(recursive: true);
      _maxSizeFile.writeAsStringSync('$bytes');
      trimPackageKernels();
      stdout.writeln('The cache keeps to ${formatSize(bytes)} now.');
      return 0;
    default:
      stderr.write(_cacheUsage);
      return 64;
  }
}

/// Deletes what hottest put into [root] and returns how many bytes that
/// freed. Keeps the `max_size` setting and anything else in there.
int cleanCache(Directory root) {
  if (!root.existsSync()) {
    return 0;
  }
  var freed = 0;
  for (final entry in _ownEntries(root)) {
    if (entry is Directory) {
      freed += bytesIn(entry);
    }
    // A link goes, not what it points to.
    entry.deleteSync(recursive: entry is Directory);
  }
  return freed;
}

/// What hottest puts into the cache, so `clean` deletes nothing else that
/// happens to be there, the `max_size` setting included.
List<FileSystemEntity> _ownEntries(Directory root) {
  return [
    for (final entry in root.listSync(followLinks: false))
      if (const {'analysis', 'kernel', 'packages', 'native'}.contains(_nameOf(entry)) ||
          (entry is Directory && RegExp(r'^dart-\d+\.\d+\.\d+(-[\w.]+)?$').hasMatch(_nameOf(entry))))
        entry,
  ];
}

/// The last segment of [entry]'s path, which ends in `\` on Windows when
/// it comes from a listing.
String _nameOf(FileSystemEntity entry) {
  final path = entry.path;
  return baseName(path.endsWith(Platform.pathSeparator) ? path.substring(0, path.length - 1) : path);
}

/// The size the cache keeps to.
int get maxCacheBytes {
  try {
    return int.parse(_maxSizeFile.readAsStringSync().trim());
  } on Object {
    return defaultMaxCacheBytes;
  }
}

/// What the package kernels may take: the rest of the cache stays small, a
/// few kernels of the project and the analysis helper, so they give way.
int packageKernelBudget() {
  final root = Directory(cacheRoot);
  if (!root.existsSync()) {
    return maxCacheBytes;
  }
  final others = [
    for (final entry in _ownEntries(root))
      if (entry is Directory && _nameOf(entry) != 'packages') bytesIn(entry),
  ];
  return maxCacheBytes - others.fold(0, (a, b) => a + b);
}

/// Trims the package kernels to what the rest of the cache leaves of its
/// limit.
void trimPackageKernels() {
  final packages = Directory('$cacheRoot/packages');
  if (packages.existsSync()) {
    keepRecentPackageKernels(packages, maxBytes: packageKernelBudget());
  }
}

/// Deletes the least recently used package kernels beyond [maxBytes].
void keepRecentPackageKernels(Directory directory, {required int maxBytes}) {
  final kernels = directory.listSync().whereType<File>().where((it) => it.path.endsWith('.dilp')).toList()
    ..sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
  var bytes = 0;
  for (final kernel in kernels) {
    bytes += kernel.lengthSync();
    if (bytes > maxBytes) {
      kernel.deleteSync();
      final libraries = File('${kernel.path}.libraries');
      if (libraries.existsSync()) {
        libraries.deleteSync();
      }
    }
  }
}

/// The bytes of the files in [directory], without following links, and
/// without those that a running hottest deletes meanwhile or that can't be
/// read.
int bytesIn(Directory directory) {
  final List<FileSystemEntity> entries;
  try {
    entries = directory.listSync(followLinks: false);
  } on FileSystemException {
    // Unreadable, or gone meanwhile. Its siblings still count.
    return 0;
  }
  var bytes = 0;
  for (final entry in entries) {
    if (entry is Directory) {
      bytes += bytesIn(entry);
    } else if (entry is File) {
      try {
        bytes += entry.lengthSync();
      } on FileSystemException {
        // Gone or unreadable, it takes no space worth counting.
      }
    }
  }
  return bytes;
}

/// `2GB`, `500MB`, `1.5G`, `800k` or plain bytes, in powers of 1024.
int? parseSize(String size) {
  final match = RegExp(r'^\s*(\d+(?:\.\d+)?)\s*([kmgt]?)i?b?\s*$', caseSensitive: false).firstMatch(size);
  if (match == null) {
    return null;
  }
  // '' finds itself at 0 in any string, plain bytes are unit 0.
  final unit = ' kmgt'.indexOf(match.group(2)!.toLowerCase().padLeft(1));
  final bytes = double.parse(match.group(1)!) * (1 << (10 * unit));
  // Far beyond any disk, and beyond an int before that.
  return bytes < (1 << 60) ? bytes.round() : null;
}

String formatSize(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return unit == 0 ? '$bytes B' : '${value.toStringAsFixed(value < 10 ? 1 : 0)} ${units[unit]}';
}

import 'dart:io';
import 'dart:math';

/// The processors this process may use: [Platform.numberOfProcessors]
/// counts those of the machine, also in a container that may use fewer.
int availableProcessors() {
  if (!Platform.isLinux) {
    return Platform.numberOfProcessors;
  }
  return usableProcessors(
    online: Platform.numberOfProcessors,
    status: _read('/proc/self/status'),
    cpuMax: _read('/sys/fs/cgroup/cpu.max'),
  );
}

String? _read(String path) {
  try {
    return File(path).readAsStringSync();
  } on FileSystemException {
    return null;
  }
}

/// The fewest of [online] processors, those the `Cpus_allowed_list` of
/// [status] (`/proc/self/status`) allows, and the quota of [cpuMax] (cgroup
/// v2 `cpu.max`, like `800000 100000` for 8).
int usableProcessors({required int online, String? status, String? cpuMax}) {
  var usable = online;
  final allowed = RegExp(r'^Cpus_allowed_list:\s*(\S+)', multiLine: true).firstMatch(status ?? '')?.group(1);
  if (allowed != null) {
    var count = 0;
    for (final range in allowed.split(',')) {
      final [first, ...rest] = range.split('-').map(int.parse).toList();
      count += (rest.isEmpty ? first : rest.single) - first + 1;
    }
    usable = min(usable, count);
  }
  final [quota, period, ...] = [...(cpuMax ?? '').trim().split(' '), '', ''];
  final quotaUs = int.tryParse(quota);
  final periodUs = int.tryParse(period);
  if (quotaUs != null && periodUs != null && periodUs > 0) {
    usable = min(usable, max(1, (quotaUs / periodUs).ceil()));
  }
  return max(1, usable);
}

/// Splits [workers] between pools by their [weights], at least one each, and
/// no more than [workers] together unless there are more pools than that.
///
/// A pool that ends its tests early hands its workers to the others.
List<int> shareWorkers(int workers, List<int> weights) {
  final total = weights.fold(0, (sum, it) => sum + it);
  final exact = [
    for (final weight in weights)
      if (total == 0) workers / weights.length else workers * weight / total,
  ];
  final counts = [for (final share in exact) max(1, share.floor())];
  // The rest to the largest remainders, while workers are left.
  final byRemainder = [for (var i = 0; i < weights.length; i++) i]
    ..sort((a, b) => (exact[b] - exact[b].floor()).compareTo(exact[a] - exact[a].floor()));
  for (final i in byRemainder) {
    if (counts.fold(0, (sum, it) => sum + it) >= workers) {
      break;
    }
    counts[i]++;
  }
  // A pool raised to one takes from the largest.
  while (counts.fold(0, (sum, it) => sum + it) > workers) {
    final largest = counts.indexOf(counts.reduce(max));
    if (counts[largest] == 1) {
      break;
    }
    counts[largest]--;
  }
  return counts;
}

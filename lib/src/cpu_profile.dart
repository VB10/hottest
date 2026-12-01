import 'dart:convert';
import 'dart:io';

import 'package:vm_service/vm_service.dart';

/// Samples the CPU of a worker through its VM service, for `HOTTEST_PROFILE`.
///
/// The samples are read once, when the worker exits. Reading them while
/// tests run pauses the isolate long enough that real-time timeouts in the
/// tests fire, which changed what they did. The VM keeps the latest samples
/// in a ring buffer, so a long run keeps its end.
class CpuProfiler {
  CpuProfiler(this._service, this._isolateId);

  final VmService _service;
  final String _isolateId;
  final Map<String, int> self = {};
  final Map<String, int> inclusive = {};
  final Map<String, Map<String, int>> callers = {};
  int total = 0;

  static Future<CpuProfiler> start(VmService service, String isolateId) async {
    // Microseconds between samples, `HOTTEST_PROFILE_PERIOD`: a single short
    // test needs more than the default gives.
    await service.setFlag('profile_period', Platform.environment['HOTTEST_PROFILE_PERIOD'] ?? '4000');
    await service.clearCpuSamples(isolateId);
    return CpuProfiler(service, isolateId);
  }

  Future<void> _drain() async {
    try {
      final samples = await _service.getCpuSamples(_isolateId, 0, 1 << 62);
      await _service.clearCpuSamples(_isolateId);
      final functions = samples.functions ?? const [];
      final names = [for (final f in functions) _name(f)];
      for (final sample in samples.samples ?? const <CpuSample>[]) {
        final stack = sample.stack ?? const [];
        total++;
        if (stack.isEmpty) {
          continue;
        }
        self.update(names[stack.first], (v) => v + 1, ifAbsent: () => 1);
        for (var k = 0; k + 1 < stack.length; k++) {
          final m = callers.putIfAbsent(names[stack[k]], () => {});
          m.update(names[stack[k + 1]], (v) => v + 1, ifAbsent: () => 1);
        }
        for (final name in {for (final i in stack) names[i]}) {
          inclusive.update(name, (v) => v + 1, ifAbsent: () => 1);
        }
      }
    } catch (e, stackTrace) {
      stderr.writeln('CPU samples of the worker failed: $e\n$stackTrace');
    }
  }

  Future<void> stop(String path) async {
    await _drain();
    File(path)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(jsonEncode({'total': total, 'self': self, 'inclusive': inclusive, 'callers': callers}));
  }
}

String _name(ProfileFunction function) {
  final f = function.function;
  if (f is FuncRef) {
    final owner = f.owner;
    var prefix = '';
    if (owner is ClassRef) {
      prefix = '${owner.name}.';
    } else if (owner is FuncRef) {
      prefix = '${owner.name}.';
    }
    final library = function.resolvedUrl ?? '';
    final file = library.split('/').last;
    return '$prefix${f.name} ($file)';
  }
  if (f is NativeFunction) {
    return 'native ${f.name}';
  }
  return '$f';
}

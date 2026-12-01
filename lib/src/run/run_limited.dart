import 'dart:async';
import 'dart:math';

/// Runs [tasks], at most [count] at a time.
Future<void> runLimited(int count, List<Future<void> Function()> tasks) async {
  var next = 0;
  Future<void> lane() async {
    while (next < tasks.length) {
      await tasks[next++]();
    }
  }

  await Future.wait([for (var i = 0; i < min(max(1, count), tasks.length); i++) lane()]);
}

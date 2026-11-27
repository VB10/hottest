# Changelog

## 0.1.0

- First release.
  Runs the tests of a Flutter or Dart project in warm workers, with the same outcome as `flutter test` and `dart test`.
- Compiles one entrypoint for all test files, incrementally, and caches the kernel and one kernel per package in `~/.cache/hottest`.
- Runs the tests that failed last time first, and the longest files first.
- `--watch` hot reloads saved files into the warm workers and reruns the selected tests.
- Replays a failed test in a fresh worker and reports tests that depend on state other tests left behind.
- Supports sharding, randomized order, JSON and JUnit reports, and coverage.

# robot_runner

Runs the robot tests of a Flutter project in warm `flutter_tester` workers instead of one process per file.

- Compiles one entrypoint with all robot tests, only when a source changed, and incrementally.
- Hands out single tests to warm workers, longest first, so one long file no longer sets the wall time.
- Prints a test's output only when it fails.
- Kills and replaces a worker whose test runs past 90 seconds.
- Replays a failed test in a fresh worker, after the earlier tests of its file.
  When it passes there, it depends on state an earlier test left behind, and the runner lists the candidates.
- `--watch` hot reloads saved files into the warm workers and reruns the selected tests.
  It watches every package the tests compile from: this project, path dependencies, the pub cache and the Flutter SDK.
  A changed `pubspec.lock` or package config restarts compiler and workers.
- The compile cache covers the same files, as the compiler lists every source it reads.

## Usage

Run it from the root of the Flutter project.
The project needs no dependency on this package: the worker is copied next to the generated entrypoint and compiled with the project's packages.

```bash
dart pub get --directory=path/to/robot_runner
dart path/to/robot_runner/bin/robot_runner.dart                       # all robot tests
dart path/to/robot_runner/bin/robot_runner.dart --name="navigates"    # tests whose name contains it
dart path/to/robot_runner/bin/robot_runner.dart --watch --name="navigates"
dart path/to/robot_runner/bin/robot_runner.dart --check-static-state  # audit shared state
```

Run `flutter test` once after changing assets, the runner reuses `build/unit_test_assets`.
macOS only for now.

## Tests that depend on other tests

Workers reuse their isolate, so state one test leaves behind is still there for the next.
A test that fails in a shared worker and passes in a fresh one gets a report like this:

```text
⚠ failed after other tests in a shared worker, passed in a fresh one: settings_test.dart opens settings
  Static fields that differ in the worker it failed in, compared to the fresh one:
  reassigned  test/helpers/server.dart requestCount: _Smi 0 -> _Smi 3
  Variables the tests of its file share:
    test/settings_test.dart:7 calls is created once and changed by a test or setUp (line 9), the change stays for the next test
```

- The static fields come from both workers, read through the VM service right after the test ran.
  Values compare by shape, because object identities differ between processes: primitives by value, collections by length, objects by type.
- The variables come from reading the test file: variables in `main()` or a `group()` that `setUpAll` or a test assigns, or a test changes, without a reset in `setUp`, `tearDown` or `addTearDown`.

`--check-static-state` audits the whole suite instead: every static field the tests changed in any worker, and the shared variables of every test file.
Fields the harness resets for every test on purpose go in `test/static_state_ignore.txt`, one prefix of the qualified name per line.

Both checks are shallow: a change deep inside an object graph is invisible.

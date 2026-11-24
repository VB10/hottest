# shuttle

Runs the tests of a Flutter project in warm `flutter_tester` workers instead of one process per file.
A Dart package without `flutter_test` runs on warm Dart VM workers instead, with the Dart SDK that runs shuttle.
It runs the same tests as `flutter test`, with the same outcome, on the suites of 20 popular Flutter packages.

- Compiles one entrypoint with all test files, only when a source changed, and incrementally.
- A worker runs a whole file in declaration order, like `dart test`, so `setUpAll` and lazily created state run once per file.
  Files go out longest first, and idle workers take tests from the end of files still running, so one long file no longer sets the wall time.
  They leave a file alone when setting it up again, measured as its first test in a worker, costs more than half of the time left on it.
- Runs the files with tests that failed last time first, so a red result shows up within seconds.
  `--test-randomize-ordering-seed` shuffles files and tests instead.
- Prints a test's output only when it fails.
- Shows a live view in an interactive terminal: a progress bar with counts and the time left, every worker with the test it runs and for how long, and failures as they happen.
  Without a terminal, or with `CI` set, it prints a character per test instead.
- Kills and replaces a worker whose test runs past 90 seconds.
- Replays the failed tests of a file in a fresh worker, alone first, then after the earlier tests of their file when they fail alone too.
  A test that passes there depends on state another test left behind: it counts as flaky and fails the run, and the runner lists the candidates.
- `--watch` hot reloads saved files into the warm workers and reruns the selected tests.
  It watches every package the tests compile from: this project, path dependencies, the pub cache and the Flutter SDK.
  A changed `pubspec.lock` or package config restarts compiler and workers.
  Hot reload keeps the values of globals and statics, so a changed `final` or `var` initializer restarts the workers instead, and so does a change hot reload rejects.
  Constants reload.
- The compile cache covers the same files, as the compiler lists every source it reads.

## Usage

Run it from the root of the Flutter project.
The project needs no dependency on this package: the worker is copied next to the generated entrypoint and compiled with the project's packages.

`bin/shuttle` starts shuttle as a native executable in `~/.cache/shuttle`, compiled with the `dart` on the `PATH` again after every change to shuttle or to that SDK.
It starts in milliseconds, so a small package finishes before `dart test` has loaded.
Link it into the `PATH`, for example `ln -s path/to/shuttle/bin/shuttle ~/.local/bin/shuttle`.
A project on a newer Dart than that `dart` relaunches shuttle as a native executable of that Dart.
`bin/launch.dart` starts it from a kernel snapshot instead, a few hundred milliseconds slower.
Starting `bin/shuttle.dart` from source compiles it each time, which takes seconds.

```bash
dart pub get --directory=path/to/shuttle
path/to/shuttle/bin/shuttle                                            # starts in milliseconds, takes the same flags
dart path/to/shuttle/bin/shuttle.dart                                  # all tests in test/
dart path/to/shuttle/bin/shuttle.dart --name="navigates"               # tests whose name contains it
dart path/to/shuttle/bin/shuttle.dart --watch --name="navigates"
dart path/to/shuttle/bin/shuttle.dart --check-static-state             # audit shared state
dart path/to/shuttle/bin/shuttle.dart --exclude=test/a_test.dart       # leave out files
dart path/to/shuttle/bin/shuttle.dart test/widgets test/a_test.dart     # only these files and directories
dart path/to/shuttle/bin/shuttle.dart --isolate-files                  # a fresh worker per file
dart path/to/shuttle/bin/shuttle.dart --flutter-command="puro flutter" # another SDK
dart path/to/shuttle/bin/shuttle.dart --dart-define=FLAVOR=dev         # like flutter test
```

`shuttle --help` lists all options.
It finds the project's packages in `.dart_tool/package_config.json` here or in a parent folder, so packages of a pub workspace work too.

Flutter tests run with the Flutter SDK that pub get ran with, Dart tests with the Dart SDK that runs shuttle.
Pick another one with one of these flags:

- `--flutter-sdk=<folder>` or `--dart-sdk=<folder>`, the SDK itself.
- `--flutter-binary=<path>` or `--dart-binary=<path>`, an executable that behaves like `flutter` or `dart`.
- `--flutter-command=<command>` or `--dart-command=<command>`, split at spaces, like `puro flutter`.

shuttle asks a `flutter` for its root with `--version --machine`, and a `dart` by running a script that prints where its VM lives.
It refuses a Flutter SDK other than the one pub get ran with, since the packages would not compile with it.
When that SDK's Dart is newer than the one running shuttle, shuttle runs again on it, so its analyzer knows the project's language.
The packages for each Dart version are resolved once into `~/.cache/shuttle`.

Every file is set up like `flutter test` does it.
Its golden files compare next to the file, its closest `flutter_test_config.dart` wraps its tests, and `@TestOn` and `testOn` leave out tests for other platforms.
`@Timeout`, `@Skip` and `@Tags` at the top of the file apply to its tests when they are literals.
From `dart_test.yaml`, `timeout`, `test_on`, `skip` and the `skip` and `timeout` of `tags` apply.
`retry`, `concurrency`, `paths` and presets are not read.
A file that does not compile fails as `loading <file>`, and the other files still run.

The runner bundles the assets into `build/unit_test_assets` with a trivial `flutter test` run, only when `pubspec.yaml`, the lockfile or an asset changed.
In `--watch`, a changed asset restarts compiler and workers, which rebundles it.

It finds `flutter_tester` for macOS, Linux and Windows hosts.
Linux and Windows are not tested yet.

## CI

The flags follow `flutter test` and `dart test`:

```bash
dart path/to/shuttle/bin/shuttle.dart \
  --total-shards=4 --shard-index=0 \
  --test-randomize-ordering-seed=random \
  --file-reporter=json:build/reports/tests.json \
  --file-reporter=junit:build/reports/tests.xml \
  --coverage
```

- `--total-shards` and `--shard-index` split the selected tests round-robin, so every shard gets a similar mix.
- `--test-randomize-ordering-seed` shuffles files and their tests instead of running the longest files first, and prints the seed to rerun the same order.
- `--file-reporter=json:<path>` writes the event protocol of `dart test --reporter json`, with the line of every test.
  `--file-reporter=junit:<path>` writes JUnit XML.
  Both list a failure with its output.
- `--coverage` writes the line coverage of the project's `lib/` to `coverage/lcov.info`, `--coverage-path` elsewhere.
  It is collected from every worker before it exits.

A worker runs one test binding, and Flutter runs a binding only on the root isolate.
When a test file installs another binding than the files before it, for example `testWidgets` next to a custom binding, the worker leaves the file out.
Those files get their own workers, and the workers are split between the bindings by the time their tests took last time.
A binding that runs out of tests hands its workers to the others.

### Kernel cache

After each compile the kernel goes to `~/.cache/shuttle/kernel`, one per SDK, compile options and `pubspec.lock`, with the timings of the run.
A build directory without a kernel starts from it, and only the files whose content changed compile, in 1 to 2 seconds.
That covers a fresh CI checkout, a worktree and a new clone alike: the compiler knows the project's files by their place below a virtual root, `org-dartlang-root:///test/a_test.dart`, so the kernel holds no path of the checkout.
The root is the lowest directory that holds the project and its relative path dependencies.
Stack traces, compile errors and test locations print with the real paths.
A test that reads the URI of a stack frame itself sees the virtual one, like spot's timeline for the lines of the test files.
`--watch` compiles with the real paths.
Cache the directory on CI like the pub cache, keyed by the lockfile, for example with `actions/cache` on `~/.cache/shuttle`.
The four newest kernels stay, a few hundred megabytes each.

A changed `pubspec.lock` has no kernel yet, and the compiler drops a kernel as a whole when one of its packages moved to another version.
That compile, and the first one of another project, starts from the package kernels in `~/.cache/shuttle/packages` instead: one kernel per hosted or SDK package, valid as long as the package, everything it depends on, the SDK and the compile options are the same.
The compile then reads them and compiles only the project and its path dependencies, about 2 to 4 seconds instead of 10 to 15.
When a package has no kernel yet, a compile of the whole program split by package caches the missing ones.
It runs in a process of its own once shuttle exited, so nobody waits for it, and it logs to `build/shuttle/cache_packages.log`.
On CI, where `CI` is set, it runs next to the tests and shuttle waits for it, since the cache is saved right after the tests.
It runs there only when the job restored kernels into `~/.cache/shuttle`, a job that keeps no cache would compile them for nothing.
They take up to 4 GB, the least recently used go first.

## Where the time goes

Without a terminal, shuttle prints its phases and the summed wall and CPU time of the tests.
A test with much less CPU than wall time waits in real time, for `Future.delayed`, `runAsync` or real I/O, and fake time would end it at once.

`SHUTTLE_PROFILE=<dir>` writes `tests.json` with every test's time, CPU time, worker and output, and a CPU profile per worker.
The profile holds the last samples of each worker, by function, as `self` and `inclusive` counts.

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

### Files that set up once

A file with a `setUpAll` that is taken down again, by a `tearDownAll` or an `addTearDown`, runs in one worker, in order.
So does a file with an object that `main()` creates and its tests change.
The worker records the tear down while it declares and runs the file, so one registered in a function the `setUpAll` calls counts too.
Split over workers, every worker would set it up again: a second database on the same port, or a precompile in each.

When that made the run longer, because a worker had nothing to do while such a file still had tests, the run says so:

```text
⚠ 2 files could not run in parallel
  Their tests share what is set up once, so each file ran in one worker
  while other workers had nothing to do.

  test/api_test.dart:12  takes down after its last test what it set up
  test/cart_test.dart:8  cart is created once and changed by the tests

  ✓ Fine for a resource the tests share on purpose, like a database.
  → Otherwise set up in each test, and the file runs in parallel again.
```

That is right for a resource the tests share on purpose.
Where it only saved writing the set up twice, move it into the tests or a function they call, and the file runs in parallel again.
A variable each test assigns itself does not count, like a server every test starts and `tearDown` closes.
Neither does a `setUpAll` that nothing takes down, like one that sets a flag: it could as well be code in `main()`, so its tests run in any worker.

### Flutter's settings

Before the first test of a file, a worker puts back what tests set and `flutter_test` leaves in place.
The file then starts like in a process of its own, as it does in `flutter test`:

- the size, pixel ratio, padding and insets of views and displays
- locale, text scale, brightness and every other test value of the platform dispatcher
- a surface size set with `setSurfaceSize`
- the image cache
- `debugDefaultTargetPlatformOverride` and `timeDilation`, which a plain `test()` can leave set

Nothing is reset between the tests of one file, so a size set in `setUpAll` stays for the file.
A worker that comes back to a file after tests of another one resets again, unless the file had changed a setting itself.

Out of reach: mock handlers of platform channels, which Flutter cannot list or clear, and the state of plugins and of the app's own singletons.

`--check-static-state` audits the whole suite instead: every static field the tests changed in any worker, and the shared variables of every test file.
Fields the harness resets for every test on purpose go in `test/static_state_ignore.txt`, one prefix of the qualified name per line.

Both checks are shallow: a change deep inside an object graph is invisible.

A suite built on singletons, which every file sets up its own way, needs `--isolate-files`.
Each file then runs in a fresh worker of its own, like `flutter test` runs it, while the next one starts.
It keeps the compile cache and the warm start, but runs the files of a worker one after another.

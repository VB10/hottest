# hottest

**Your Flutter tests, 3–4× faster on a rerun, 11.7× on a 50,000-test app.**

`hottest` is a drop-in replacement for `flutter test` and `dart test`.
It compiles the whole suite once into one kernel, keeps that kernel and the compiled packages between runs, runs the tests in warm `flutter_tester` and Dart VM workers instead of a new process per file, and hot-reloads edits under `--watch`.
Your tests stay as they are.

> [!NOTE]
> **hottest is an experiment.** It shows how fast Flutter and Dart test runs get without process startup per file, recompiling what did not change, and one slow file holding up the run.
> I hope the ideas end up in `flutter test` and `dart test` themselves.

---

## The numbers

Five open-source Flutter apps, from 2,200 to 49,761 tests, each on the Flutter version it pins.
Each runner runs once with the same parallelism, and once with its own default.
A run counts only when every test passed, and both runners ran the same tests with the same result, compared test by test.
[benchmark/](benchmark/README.md) has the scripts and the rules to run it yourself.

- **Warm**: nothing changed since the last run, the rerun before a commit.
- **Cold**: the first run in a checkout, without `build/` and without hottest's caches.

### With the same parallelism

`flutter test --concurrency=N` time → `hottest --workers=N` time, with N the logical CPUs of the machine.
That is what you get when you tune `flutter test` to your machine, and more than hottest's default of 3 workers per 4 CPUs.

| App | M5 Max (N = 18), warm | M5 Max (N = 18), cold | M1 Max (N = 10), warm | M1 Max (N = 10), cold |
| --- | ---: | ---: | ---: | ---: |
| [lotti](https://github.com/matthiasn/lotti) | 1529 s → **112 s** · **13.6×** | 1752 s → 1504 s · 1.2× | 3032 s → **207 s** · **14.7×** | 3418 s → 2242 s · 1.5× |
| [plezy](https://github.com/edde746/plezy) | 106 s → **38 s** · **2.8×** | 125 s → 116 s · 1.1× | 177 s → **47 s** · **3.8×** | 216 s → 150 s · 1.4× |
| [zulip](https://github.com/zulip/zulip-flutter) | 29 s → **13 s** · **2.2×** | 37 s → 23 s · 1.6× | 45 s → **18 s** · **2.5×** | 56 s → 31 s · 1.8× |
| [mhabit](https://github.com/FriesI23/mhabit) | 54 s → **19 s** · **2.9×** | 68 s → 58 s · 1.2× | 91 s → **35 s** · **2.6×** | 110 s → 89 s · 1.2× |
| [wger](https://github.com/wger-project/flutter) | to come | 43 s → 19 s · 2.2× | 56 s → **17 s** · **3.2×** | 72 s → 34 s · 2.2× |
| **All but lotti** | to come | 1.3× | **3.2×** | 1.5× |

Both are the median of 2 runs, lotti 1 run, all with hottest `48268b6`.
wger warm on the M5 Max is still to come: the Mac slept during one of its runs, see [benchmark/](benchmark/README.md).

### With each runner's default, on a developer machine

`flutter test` time → `hottest` time.

| App | Tests | M5 Max, warm | M5 Max, cold | M1 Max, warm | M1 Max, cold |
| --- | ---: | ---: | ---: | ---: | ---: |
| lotti | 49,761 | 1473 s → **126 s** · **11.7×** | | 3094 s → **247 s** · **12.5×** | 3499 s → 2209 s · 1.6× |
| plezy | 8,511 | 122 s → **48 s** · **2.6×** | 140 s → 116 s · 1.2× | 237 s → **47 s** · **5.1×** | 266 s → 162 s · 1.6× |
| zulip | 3,925 | 29 s → **11 s** · **2.7×** | 37 s → 23 s · 1.6× | 53 s → **17 s** · **3.1×** | 64 s → 34 s · 1.9× |
| mhabit | 2,669 | 60 s → **17 s** · **3.6×** | 72 s → 55 s · 1.3× | 115 s → **32 s** · **3.6×** | 132 s → 87 s · 1.5× |
| wger | 2,200 | 42 s → **8.7 s** · **4.8×** | 51 s → 21 s · 2.4× | 76 s → **15 s** · **5.1×** | 89 s → 33 s · 2.7× |
| **All but lotti** | | **3.0×** | 1.4× | **4.4×** | 1.8× |

The M5 Max numbers are the median of 2 runs, the M1 Max numbers 1 run.
lotti cold on the M5 Max is still to come.

The gain is largest on a rerun, when hottest has nothing to compile and runs the tests on warm workers.
A cold run still compiles everything, so it gains less.

### On CI

`flutter test` time → `hottest` time.

- **Cached**: a fresh clone that restored the caches of both runners, a CI job with a cache, see [On CI, with a cache](#on-ci-with-a-cache).
- **Cold**: no cache, a CI job without one.

| App | Blacksmith 16 vCPU, cached | Blacksmith 16 vCPU, cold | Blacksmith 4 vCPU, cached | Blacksmith 4 vCPU, cold | GitHub Actions, cached | GitHub Actions, cold |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| plezy | 154 s → **56 s** · **2.7×** | 217 s → 129 s · 1.7× | 399 s → **149 s** · **2.7×** | 402 s → 150 s · 2.7× | 1767 s → **290 s** · **6.1×** | |
| zulip | 39 s → **19 s** · **2.0×** | 48 s → 31 s · 1.6× | 90 s → **34 s** · **2.7×** | 91 s → 52 s · 1.7× | 325 s → **161 s** · **2.0×** | 316 s → 158 s · 2.0× |
| mhabit | | | 177 s → **68 s** · **2.6×** | 168 s → 79 s · 2.1× | | |
| wger | 50 s → **11 s** · **4.4×** | 71 s → 27 s · 2.6× | 110 s → **24 s** · **4.5×** | 110 s → 33 s · 3.3× | 553 s → **99 s** · **5.6×** | 541 s → 112 s · 4.8× |

Blacksmith 16 vCPU is the median of 3 runs, the others 1 run.
GitHub Actions is `ubuntu-latest` with 2 vCPUs, where `flutter test` runs one file at a time by default.
The empty cells are still to come, and lotti on CI too.

---

## Where the time goes, and what hottest does about it

| `flutter test` spends time on | hottest instead |
| --- | --- |
| Starting a `flutter_tester` process for every test file | runs the files in a few warm workers, and resets Flutter's test state between files |
| Compiling each test file with the app and its packages | compiles one entrypoint for all files, incrementally from the last kernel, or not at all when nothing changed |
| Compiling the packages again in a new checkout or after a `pubspec.lock` change | keeps a kernel of every package in `~/.cache/hottest/packages` and compiles only your code |
| One long file running on one core while the others are done | starts the longest files first, from recorded timings, and moves tests of a running file to an idle worker |
| Booting the `flutter` CLI | starts as a native executable |
| Bundling the test assets on every run | bundles them only when `pubspec.yaml`, `pubspec.lock` or an asset changed, while it compiles |
| Running the failing file wherever it falls in the order | runs the files that failed last time first |

### `--watch`

`hottest --watch` keeps the compiler and the workers running.
On a save, in your project, a path dependency, the pub cache or the Flutter SDK, it compiles only the change and hot-reloads it into the workers.
When a change cannot be hot-reloaded, like a changed `final` initializer, it restarts the workers.

### The kernel cache

hottest keeps the compiled kernel of each checkout in `~/.cache/hottest/kernel`, keyed by its path, the SDK, the compile flags and `pubspec.lock`.
The kernel names files by their real paths, like `flutter test`, so a test that finds its own file through a stack frame or `Platform.script` reads the right one.
A new `git worktree` or a clone into another folder has no kernel of its own yet and starts from the package kernels.

---

## Try it

On macOS and Linux:

```bash
curl -fsSL https://raw.githubusercontent.com/passsy/hottest/main/install.sh | sh
```

On Windows, in PowerShell:

```powershell
irm https://raw.githubusercontent.com/passsy/hottest/main/install.ps1 | iex
```

It installs hottest as a native executable from the latest release to `~/.hottest/bin`, checks it against the release's checksums, and adds it to your PATH.
Run it again to update, `HOTTEST_VERSION=0.2.0` picks a version.
The first release is still to come, until then install from a checkout, see below.

The project you test needs no change to its `pubspec.yaml` or its tests.

```bash
cd my_flutter_app

hottest                              # run all tests in test/
hottest --watch                      # hot-reload tests on every save
hottest --watch --name="checkout"    # only the tests that match
hottest test/widgets test/a_test.dart
```

**With pub:** `dart pub global activate hottest` works on every platform Dart runs on, also those without a release, like Windows on Arm, once hottest is on pub.dev.
Every start then boots a Dart VM first, about 0.15 s: a CI job won't notice, you will on every run in a terminal.

**From a checkout**, to work on hottest: link its launcher, which compiles hottest to a native executable in `~/.cache/hottest` and again after every change.
`dart pub global activate --source path .` compiles hottest from source on every start instead, about 5 s.

```bash
dart pub get
ln -s "$PWD/bin/hottest" ~/.local/bin/hottest
```

### On CI, with a cache

Without a cache, every CI job is a cold run: hottest compiles the whole suite and doesn't know which tests take longest.
Keep `~/.cache/hottest` between jobs and a job starts where the last one stopped.
It holds:

- **The kernel** of the last compile, one per checkout path, SDK, `--dart-define`s and `pubspec.lock`. The next job compiles only the files that changed.
- **The kernel of each package**, so a job after a dependency change still compiles only the project and the changed packages.
- **The test timings**, so the longest files start first and the workers get the same amount of work.

What hottest learned about files that need a worker of their own stays in `build/hottest` and isn't cached, so a CI job learns it again.

hottest prunes the cache itself. It keeps the 4 newest kernels and at most 4 GB of package kernels, the least recently used go first.

On GitHub Actions:

```yaml
jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: subosito/flutter-action@v2
        with:
          flutter-version-file: pubspec.yaml  # reads environment: flutter:
          cache: true                       # the Flutter SDK and the pub cache
      - run: flutter pub get
      - run: dart pub global activate hottest

      - uses: actions/cache/restore@v4
        with:
          path: ~/.cache/hottest
          key: hottest-${{ runner.os }}-${{ hashFiles('**/pubspec.lock') }}-${{ github.run_id }}
          restore-keys: |
            hottest-${{ runner.os }}-${{ hashFiles('**/pubspec.lock') }}-
            hottest-${{ runner.os }}-

      - run: hottest --file-reporter=junit:build/reports/tests.xml

      - uses: actions/cache/save@v4
        if: always() && github.ref == 'refs/heads/main'
        with:
          path: ~/.cache/hottest
          key: hottest-${{ runner.os }}-${{ hashFiles('**/pubspec.lock') }}-${{ github.run_id }}
```

Why it looks like this:

- **A new key per run.** A GitHub cache entry can't be overwritten, so a fixed key keeps the first run's timings forever.
  `github.run_id` in the key saves a fresh entry, and `restore-keys` finds the newest one.
- **Restore and save are separate steps.** `actions/cache` saves only when the job succeeds, and a failing run has the newest timings too. `if: always()` saves them anyway.
- **Save only on the default branch.** Pull requests can restore the caches of the default branch, so they start from the kernel of `main` and compile only what they changed.
  An entry per pull request run would fill the 10 GB a repository gets and push out the other caches, the pub cache among them.
- **The lockfile in the key.** A job restores a kernel of the same dependencies first. After a dependency change it falls back to the newest entry, whose package kernels still fit the packages that didn't change.
- **With `--total-shards`,** add the shard to the keys, like `hottest-${{ runner.os }}-shard${{ matrix.shard }}-…`.
  The shards of a run would otherwise save under the same key, and only the first one gets saved, with the timings of its own tests only.

The kernel names the test files by their absolute path, as `flutter test` does.
GitHub's runners check out to the same path on every job, so it stays valid. The timings are kept with the kernel. A runner that checks out to a new path each time gets only the package kernels.
When `XDG_CACHE_HOME` is set, the cache is in `$XDG_CACHE_HOME/hottest` instead, and that is the path to cache.

The CI flags are those of `flutter test` and `dart test`: `--total-shards`, `--shard-index`, `--test-randomize-ordering-seed`, `--file-reporter=json:<path>`, `--file-reporter=junit:<path>`, `--coverage`, `--dart-define`, `--flutter-command="puro flutter"`.
`hottest --help` lists them all.

---

## Tests that share state

A warm worker runs many files, so a test can see what an earlier file left in a global or a singleton.
`flutter test` hides that, since every file gets a new process.

- **A failed test runs again in a fresh worker.** When it passes there, hottest counts it as flaky and the run still passes.
  It names the test that ran right before it in the shared worker: an earlier test may have left state behind, or the test is flaky itself.
  hottest doesn't investigate further during a run. The file gets a worker of its own from then on.
- **`hottest --check-static-state`** looks for static fields and shared test variables that tests change, across the whole suite.
- **`hottest --isolate-files`** gives every file a fresh worker, like `flutter test`, and keeps the kernel caches.
  A suite built on app-wide singletons, like `GetIt` set up in a test's `main()`, needs it until the tests reset what they set up.

A first run has no history of which files need a worker of their own, which is part of why a cold run gains less.

To find what tests share, hottest reads the test files with the analyzer your project already has, any version from 5 on, so it knows the language your project uses.
A project without one gets an analyzer of its own once, which hottest fetches with `dart pub get`.

hottest supports `flutter_test_config.dart`, golden files, `@TestOn`, `@Timeout`, `@Skip`, `@Tags`, `dart_test.yaml`, pub workspaces, several custom test bindings, and macOS, Linux and Windows.
It runs the tests of projects on Flutter 3.19 or Dart 3.3 and newer, each compiled with the SDK its `pub get` ran with.

---

## Why this exists

Flutter developers wait on `flutter test` to start processes, compile packages that did not change, and finish one long file on one core.
Warm workers, a kept kernel and tests that move to an idle worker do not need a separate runner.
**I'd like to see the best of hottest in `flutter test` and `dart test`.**
Until then, try it on your suite, and open an issue with your numbers or ideas.

---

<details>
<summary><strong>How it was measured</strong></summary>

- **Machines:** Apple M5 Max (18 logical CPUs, 64 GiB, macOS 26.5), Apple M1 Max (10 logical CPUs, 32 GiB), Blacksmith `blacksmith-16vcpu-ubuntu-2404` and `blacksmith-4vcpu-ubuntu-2404`, GitHub Actions `ubuntu-latest`.
- **hottest:** commit `48268b6` for the same parallelism; for the defaults `7390b4e`, `1811d4b` for lotti on the M1 Max, and `3964555` for mhabit on CI, after a fix that stopped Linux from rebuilding mhabit's native library on every run.
- **Apps and Flutter versions:** lotti `f2218ea` on 3.47.9 (with `--exclude-tags=eval-live`, as its CI), plezy `b3d4e66` on 3.47.1, zulip `c0bbf76` on its pinned Flutter commit `a29b620`, mhabit `d54493c` on 3.47.9, wger `6fc0158` on 3.50.1.
  [puro2](https://puro2.phntm.xyz) installs each version.
- **Parallelism:** the same N for both, the logical CPUs of the machine, or the default of each runner. `flutter test` runs half the logical CPUs at once by default, hottest 3 workers per 4.
- **Method:** [benchmark/run.dart](benchmark/run.dart), with the rules in [benchmark/README.md](benchmark/README.md).
  The runners take turns, nothing else runs during a sample, and hottest starts from an empty cache folder of its own.
- **Not in the numbers:** apps whose tests fail under `flutter test` itself on some runs, and apps whose tests need `--isolate-files` with hottest.

</details>

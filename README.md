# hottest

**Your Flutter and Dart tests, up to 8.8× faster.**

`hottest` is a drop-in replacement for `flutter test` and `dart test` engineered around one obsession: **speed**. It compiles your test suite once, caches everything that didn't change, keeps warm `flutter_tester` and Dart VM workers alive, steals tests out of slow files, and hot-reloads edits in ~200 ms — with zero changes to your tests.

> [!NOTE]
> **hottest is currently an experiment.** It exists to prove how fast Flutter and Dart test runs can be when process startup, redundant recompilation, and per-file scheduling bottlenecks are removed. My hope is that the ideas proven here get adopted directly into the official `flutter test` and `dart test` runners.

---

## The Numbers

Measured across **8 popular open-source Flutter & Dart packages** (231 sequential trials, identical test counts verified, Apple M5 Max · Flutter 3.50.1 · Dart 3.14.0):

| Metric | Official runner | `hottest` | Gain |
| --- | ---: | ---: | ---: |
| **Edit → pass (`--watch` hot reload)** | `1.82 s` (`flex_color_scheme`) | **`207 ms`** | **8.8× faster** (`-1.62 s / save`) |
| **Full suite (cached kernel)** | `3.44 s` (`flutter_animate`) | **`0.61 s`** | **5.7× faster** (`-2.83 s`) |
| **Full suite (2,383 tests)** | `7.92 s` (`flex_color_scheme`) | **`1.96 s`** | **4.0× faster** (`-5.96 s`) |
| **Full suite after a 1-line `lib/` edit** | `9.03 s` (`fluent_ui`) | **`3.10 s`** | **2.9× faster** (`-5.93 s`) |
| **Pure Dart suite (`dart test`)** | `4.23 s` (`bloc`) | **`1.23 s`** | **3.5× faster** (`-3.01 s`) |
| **Time to first red failure** | `6.96 s` (`fluent_ui`) | **`1.42 s`** | **4.9× faster** (`-5.55 s`) |
| **Fresh git worktree / CI compile** | `4.29 s` (cold compile) | **`0.61 s`** | **7.0× faster** (`-3.68 s`) |
| **Breaking a 9 s single-file wall** | `9.00 s` (`go_router_test.dart`) | **`2.33 s`** (all 482 tests) | **3.9× faster than 1 file** |

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="doc/benchmarks/full-suites-dark.svg">
  <img alt="Full test suite wall time comparison between flutter test / dart test and hottest across 8 packages" src="doc/benchmarks/full-suites-light.svg">
</picture>

| Package | Files | Tests | Official | `hottest` (after `lib/` edit) | `hottest` (cached) | First run (pkg cache) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| [fluent_ui](https://github.com/bdlukaa/fluent_ui) | 46 | 445 | 9.03 s | **3.10 s** (2.9×) | **2.44 s** (3.7×) | **4.17 s** (2.2×) |
| [go_router](https://github.com/flutter/packages/tree/main/packages/go_router) | 32 | 482 | 8.89 s | **3.13 s** (2.8×) | **2.61 s** (3.4×) | **4.66 s** (1.9×) |
| [flex_color_scheme](https://github.com/rydmike/flex_color_scheme) | 66 | 2,383 | 7.92 s | **2.79 s** (2.8×) | **1.96 s** (4.0×) | **3.36 s** (2.4×) |
| [bloc](https://github.com/felangel/bloc/tree/master/packages/bloc) *(pure Dart)* | 6 | 119 | 4.23 s | **1.32 s** (3.2×) | **1.23 s** (3.5×) | **1.37 s** (3.1×) |
| [auto_route](https://github.com/Milad-Akarie/auto_route_library) | 18 | 234 | 4.21 s | **2.05 s** (2.1×) | **1.73 s** (2.4×) | **2.16 s** (1.9×) |
| [flutter_map](https://github.com/fleaflet/flutter_map) | 26 | 160 | 4.07 s | **1.77 s** (2.3×) | **1.30 s** (3.1×) | **2.04 s** (2.0×) |
| [flutter_animate](https://github.com/gskinner/flutter_animate) | 28 | 52 | 3.44 s | **0.95 s** (3.6×) | **0.61 s** (5.7×) | **1.26 s** (2.7×) |
| [flutter_bloc](https://github.com/felangel/bloc/tree/master/packages/flutter_bloc) | 9 | 94 | 2.42 s | **1.50 s** (1.6×) | **1.13 s** (2.1×) | **1.83 s** (1.3×) |

### Sub-second edit loops with `--watch`

Every time you save a file with `flutter test`, you pay for CLI boot, compilation, and process startup all over again. `hottest --watch` keeps the compiler and workers warm, compiles only the changed delta, and **hot-reloads straight into the running workers**.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="doc/benchmarks/watch-hot-reload-dark.svg">
  <img alt="Edit to pass turnaround comparison between flutter test and hottest --watch hot reload" src="doc/benchmarks/watch-hot-reload-light.svg">
</picture>

### Where the speed actually comes from

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="doc/benchmarks/cache-and-stealing-dark.svg">
  <img alt="Compile time by cache tier on fluent_ui and breaking the slow-file wall with work stealing on go_router" src="doc/benchmarks/cache-and-stealing-light.svg">
</picture>

---

## Every Feature — And How Much Time It Saves

Every piece of `hottest` exists to delete wasted seconds from your test loop:

| Feature | Bottleneck eliminated | Measured time saved | Speedup |
| --- | --- | ---: | ---: |
| **Hot-reload `--watch` mode** | Full compile + process boot on every save | **1.49 – 5.49 s / save** | **2.6× – 8.8×** |
| **Warm worker pool** | Spawning a new `flutter_tester` per test file | **0.97 – 3.02 s / run** | **1.5× – 2.3×** |
| **Single entrypoint + incremental kernel** | Cold recompiling Flutter & pub packages every run | **3.35 – 4.28 s / run** | **6.7× – 330×** compile |
| **Intra-file work stealing + longest-first** | One giant test file holding up every other CPU core | **up to 6.67 s / run** | **3.9×** vs slowest file |
| **Virtual-root shared kernel cache** | Recompiling from scratch in new worktrees & CI | **3.32 – 3.68 s / run** | **6.9× – 7.0×** compile |
| **Per-package kernel cache** | Cold compiles after `pubspec.lock` changes or new repos | **3.20 – 3.34 s / run** | **4.5× – 5.7×** compile |
| **Failed-first ordering** | Waiting for passing files before re-running the red one | **1.98 – 5.55 s** to red | **4.0× – 4.9×** |
| **Cached & parallel asset bundling** | Re-bundling unchanged `build/unit_test_assets` | **0.60 – 0.80 s / run** | **~30×** (`0 ms` wait) |
| **Native AOT launcher + warm Dart VM** | `flutter` / `dart test` CLI boot & isolate startup | **1.30 – 3.01 s / run** | **3.5× – 3.6×** |

### 1. Hot-Reload Watch Mode (`--watch`) — *saves 1.49 – 5.49 s on every save (up to 8.8×)*

Keep `hottest --watch` running while you code. When you save any file — in your project, path dependencies, pub cache, or even the Flutter SDK — `hottest` compiles the diff incrementally and hot-reloads it directly into already-warm workers:

- `flex_color_scheme` single file: `1.82 s` → **`207 ms`** (**8.8× faster**, saves **1.62 s** every save)
- `fluent_ui` single file: `1.81 s` → **`320 ms`** (**5.7× faster**, saves **1.49 s** every save)
- `go_router` single file: `2.21 s` → **`682 ms`** (**3.2× faster**, saves **1.53 s** every save)
- `go_router` **entire 482-test suite**: `8.89 s` → **`3.40 s`** (**2.6× faster**, saves **5.49 s** every save)

Constants hot-reload seamlessly; if a changed `final`/`var` initializer or structural edit can't hot-reload safely, `hottest` restarts the workers automatically.

### 2. Warm Worker Pool — *saves 0.97 – 3.02 s per run (1.5× – 2.3× faster test execution)*

`flutter test` boots a fresh `flutter_tester` OS process for every single `*_test.dart` file. With 30–100+ test files, you spend seconds just booting engines. `hottest` starts a small pool of warm `flutter_tester` (or Dart VM) workers once and streams tests to them, resetting Flutter's test settings (views, displays, `PlatformDispatcher`, surface size, image cache, `timeDilation`, `debugDefaultTargetPlatformOverride`) between files.

Comparing `hottest --isolate-files` (fresh worker per file, same cached kernel) vs warm workers:

- `go_router` (32 files): `5.62 s` → **`2.61 s`** (**2.16× faster**, saves **3.02 s**)
- `fluent_ui` (46 files): `4.50 s` → **`2.22 s`** (**2.03× faster**, saves **2.28 s**)
- `flex_color_scheme` (66 files): `2.89 s` → **`1.92 s`** (**1.50× faster**, saves **0.97 s**)
- `flutter_animate` (28 files): `0.89 s` → **`0.60 s`** (**1.48× faster**, saves **0.29 s**)

### 3. Single Entrypoint & Persistent Incremental Kernel Cache — *saves 3.35 – 4.28 s per run*

`hottest` generates one combined entrypoint for all test files and compiles incrementally from the previous kernel — or skips compilation completely when nothing changed:

- **Cold compile (no cache):** `4.29 s` (`fluent_ui`) · `3.88 s` (`go_router`)
- **After a 1-line `lib/` edit:** **`0.64 s`** (**6.7× faster**, saves **3.66 s**) · **`0.53 s`** (**7.4× faster**, saves **3.35 s**)
- **Unchanged sources (reruns / `--name` filters):** **`13 ms`** (**330× faster**, saves **4.28 s**) · **`13 ms`** (**298× faster**, saves **3.87 s**)

### 4. Intra-File Work Stealing & Longest-First Scheduling — *saves up to 6.67 s on heavy files*

In `flutter test`, one huge test file pins an entire run to a single CPU core. `hottest` schedules the longest files first using recorded timings, and the moment any worker goes idle, it **steals tests from the end of files still running** (skipping files whose `setUpAll` + `tearDownAll` or shared file state require single-worker execution, or where re-running setup would cost more than half the remaining time).

- On `go_router`, `go_router_test.dart` alone takes **9.00 s** sequentially (forcing `flutter test` to an **8.89 s** wall time). `hottest` steals tests from it across warm workers and finishes **all 482 tests in 2.33 s** — **3.9× faster than that single file alone** (saving **6.67 s**).
- Reusing recorded test timings from `~/.cache/hottest/kernel` shaves an additional **0.67 s** (`fluent_ui`) to **1.41 s** (`go_router`) off the test phase compared to running blind.

### 5. Virtual-Root Shared Kernel Cache (`org-dartlang-root:///`) — *saves 3.32 – 3.68 s per fresh checkout or CI job*

`hottest` maps project paths under a virtual root (`org-dartlang-root:///`) so compiled kernels contain zero checkout-specific filesystem paths. Create a new `git worktree`, clone into a fresh folder, or restore `~/.cache/hottest` in GitHub Actions — and your very first compile is already incremental:

- `fluent_ui` fresh checkout compile: `4.29 s` → **`0.61 s`** (**7.0× faster**, saves **3.68 s**; total run `7.09 s` → **`2.97 s`**)
- `go_router` fresh checkout compile: `3.88 s` → **`0.56 s`** (**6.9× faster**, saves **3.32 s**; total run `7.78 s` → **`3.29 s`**)

Stack traces, compile errors, and test locations still print with real file paths.

### 6. Per-Package Kernel Cache — *saves 3.20 – 3.34 s after `pubspec.lock` bumps or on brand-new projects*

When a dependency upgrades in `pubspec.lock` — or you run `hottest` on a project for the first time — the project kernel invalidates, so `hottest` falls back to pre-compiled per-package kernels in `~/.cache/hottest/packages` (keyed by package version, transitive dependencies, SDK, and compile flags) and compiles only your own code:

- `fluent_ui` compile from package cache: `4.29 s` → **`0.95 s`** (**4.5× faster**, saves **3.34 s**)
- `go_router` compile from package cache: `3.88 s` → **`0.68 s`** (**5.7× faster**, saves **3.20 s**)

Missing package kernels are populated asynchronously in a detached process after `hottest` exits locally, so you never wait for cache warming.

### 7. Failed-First Ordering — *saves 1.98 – 5.55 s to first failure (up to 4.9× faster red signal)*

When a test fails, `hottest` remembers it and puts failing files at the front of the queue on the next run:

- `fluent_ui` (injected failure in the last file): `6.96 s` (`flutter test`) → **`1.42 s`** live failure signal (**4.9× faster**, saves **5.55 s**)
- `go_router` (injected failure in the last file): `2.64 s` (`flutter test`) → **`0.65 s`** live failure signal (**4.0× faster**, saves **1.98 s**)

### 8. Cached & Parallel Asset Bundling — *saves 0.60 – 0.80 s per run*

`hottest` only rebuilds `build/unit_test_assets` when `pubspec.yaml`, `pubspec.lock`, or an asset changes — dropping asset prep from **`614 – 807 ms`** to **`13 – 26 ms`**, and running it in parallel with compilation (`0 ms` wait on cold compiles).

### 9. Native AOT Launcher & Warm Pure-Dart Workers — *saves 1.30 – 3.01 s on small & Dart suites*

From a checkout, `bin/hottest` compiles and runs a native AOT executable cached in `~/.cache/hottest`, eliminating CLI boot lag:

- Single 3-test Flutter file (`go_router/test/error_page_test.dart`): `1.80 s` (`flutter test`) → **`0.50 s`** cached (**3.6× faster**, saves **1.30 s**) / **`1.00 s`** after edit (**1.8× faster**)
- Pure Dart (`bloc`, 119 tests): `4.23 s` (`dart test`) → **`1.23 s`** cached (**3.5× faster**, saves **3.01 s**) / **`1.32 s`** after edit (**3.2× faster**)

---

## Try It in 10 Seconds

Activate from this checkout with `dart pub global activate --source path .`, or use the pub.dev command below once the package is published.
No changes to the target project's `pubspec.yaml` or test files are required.

```bash
dart pub global activate hottest
cd my_flutter_app

hottest                              # run all tests in test/
hottest --watch                      # hot-reload tests on every save
hottest --watch --name="checkout"    # sub-second TDD loop on matching tests
hottest test/widgets test/a_test.dart
```

For maximum startup speed, run these commands from the checkout root to install the native launcher.
The launcher caches the compiled executable in `~/.cache/hottest`.

```bash
dart pub get
ln -s "$PWD/bin/hottest" ~/.local/bin/hottest
```

### Faster CI in 4 Lines

Cache `~/.cache/hottest` keyed by `pubspec.lock` so fresh CI runners inherit your virtual-root kernel, per-package kernels, and test timing profile:

```yaml
- uses: actions/cache@v4
  with:
    path: ~/.cache/hottest
    key: hottest-${{ runner.os }}-${{ hashFiles('pubspec.lock') }}
    restore-keys: hottest-${{ runner.os }}-
- run: dart pub global activate hottest
- run: hottest --file-reporter=junit:build/reports/tests.xml
```

CI flags match `flutter test` / `dart test`: `--total-shards`, `--shard-index`, `--test-randomize-ordering-seed`, `--file-reporter=json:<path>`, `--file-reporter=junit:<path>`, `--coverage`, `--dart-define`, `--flutter-command="puro flutter"`. Run `hottest --help` for the full list.

---

## Keeping Warm Workers Honest

Because workers reuse isolates across tests, state a test leaks into globals or singletons can affect later tests. `hottest` handles this automatically without sacrificing speed:

- **Automatic isolated replay:** any failed test is replayed in a fresh worker. If it passes there, `hottest` marks it flaky, the run still passes, and it prints the exact static fields and shared file variables that leaked.
- **Audit your suite:** `hottest --check-static-state` scans for mutated static fields and shared test variables across the whole suite.
- **Escape hatch:** `hottest --isolate-files` gives every file a fresh worker like `flutter test` while still keeping `hottest`'s kernel caches and warm startup.
- **Compatibility:** supports `flutter_test_config.dart`, golden comparisons, `@TestOn`/`@Timeout`/`@Skip`/`@Tags`, `dart_test.yaml`, pub workspaces, multiple custom test bindings, and macOS, Linux, and Windows.
- **Supported projects:** Flutter 3.19 / Dart 3.3 and newer.
  `hottest` itself runs on Dart 3.12 or newer and compiles each project with the SDK its `pub get` ran with.

---

## Why This Exists

`hottest` is an experiment — and a proof of concept. Flutter developers lose hours every week waiting on `flutter test` to boot processes, recompile unchanged packages, and wait on single-threaded straggler files.

You shouldn't need a third-party test runner to get sub-second watch loops, warm workers, cross-worktree kernel caches, or intra-file work stealing. **I'd love to see the best parts of `hottest` upstreamed into the official `flutter test` and `dart test` runners.** Until then, give it a spin, try it on your own suites, and open an issue with your numbers or ideas.

---

<details>
<summary><strong>Benchmark Methodology &amp; Hardware Details</strong></summary>

- **Machine:** Apple M5 Max (18 logical CPUs, 64 GiB RAM), macOS 26.5 (`25F71`)
- **SDK:** Flutter 3.50.1 (stable) · Dart 3.14.0 (`macos_arm64`)
- **Method:** Strictly sequential execution (one command at a time, zero CPU contention), median of 3 timed runs per scenario (median of 5 saves for single-file `--watch` hot-reload measurements), 231 total timed trials. Every full-suite run verified exit code `0` and identical passed/skipped test counts between `flutter test`/`dart test` and `hottest`.
- **Benchmarked commits:** `fluent_ui@814bcd9`, `go_router@105a874`, `flex_color_scheme@c4a8179`, `auto_route@1505c67`, `flutter_animate@62c1204`, `flutter_map@2461d1e`, `flutter_bloc@654f15a`, `bloc@654f15a`.
- **"After `lib/` edit":** A real 1-line edit in a library file imported by the tests (verified via `--verbose` to trigger incremental frontend compilation).
- **Phase profiling:** `hottest --verbose` and `HOTTEST_PROFILE=<dir>` were used to isolate compile tiers, worker startup, asset bundling, and per-file test durations.

</details>
